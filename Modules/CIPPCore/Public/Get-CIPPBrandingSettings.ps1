function Get-CIPPBrandingSettings {
    <#
    .FUNCTIONALITY
        Internal
    .SYNOPSIS
        Loads BrandingSettings, migrates legacy inline images into the Images table,
        and returns a hydrated customBranding object for the frontend and reports.
    #>
    [CmdletBinding()]
    param(
        [switch]$PersistMigration,
        # Only which preset each report type defaults to: what the report buttons read. Skips the images.
        [switch]$ReportDefaultsOnly
    )

    $DefaultCoverStock = '/reportImages/soc.jpg'
    $AllowedCoverStock = @(
        'none',
        '/reportImages/soc.jpg',
        '/reportImages/board.jpg',
        '/reportImages/glasses.jpg',
        '/reportImages/working.jpg',
        '/reportImages/laptop.jpg',
        '/reportImages/city.jpg'
    )

    $Table = Get-CIPPTable -TableName 'Config'
    $BrandingConfig = if ($ReportDefaultsOnly) {
        Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'BrandingSettings' and RowKey eq 'BrandingSettings'" -Property 'PartitionKey', 'RowKey', 'reportDefaults'
    } else {
        Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'BrandingSettings'" | Where-Object { $_.RowKey -eq 'BrandingSettings' }
    }

    # Which preset each report type defaults to, as a report-id -> preset-id map. Stored as JSON
    # because Azure Table has no nested types, and returned as an object so the frontend does not
    # have to know that. An unparseable value is treated as unset rather than failing the whole
    # settings read — a broken default is worth far less than the rest of the branding.
    $ReportDefaults = [pscustomobject]@{}
    if ($BrandingConfig.reportDefaults) {
        try {
            $Parsed = ConvertFrom-Json -InputObject "$($BrandingConfig.reportDefaults)" -ErrorAction Stop
            if ($Parsed -is [pscustomobject]) { $ReportDefaults = $Parsed }
        } catch {
            Write-Warning "Ignoring unparseable branding reportDefaults: $($_.Exception.Message)"
        }
    }

    if ($ReportDefaultsOnly) { return [pscustomobject]@{ reportDefaults = $ReportDefaults } }

    if (-not $BrandingConfig) {
        return [pscustomobject]@{
            colour           = '#F77F00'
            secondaryColour  = ''
            logoImageId      = $null
            logoImageIds     = @()
            coverStock       = $DefaultCoverStock
            coverImageId     = $null
            coverImageIds    = @()
            logo             = $null
            logoUploads      = @()
            coverImage       = $null
            coverUploads     = @()
            footerText       = ''
            coverFooterText  = ''
            showFooter       = $true
            showPageNumbers  = $true
            watermarkText    = ''
            watermarkEnabled = $true
            coverFade        = $true
            reportDefaults   = [pscustomobject]@{}
            roleColours      = [pscustomobject]@{}
            headingFontId    = ''
            bodyFontId       = ''
        }
    }

    $Migrated = $false

    # Legacy inline logo -> Images / logo (+ seed logoImageIds)
    if ($BrandingConfig.logo -and "$($BrandingConfig.logo)" -match '^data:image\/' -and -not $BrandingConfig.logoImageId) {
        try {
            $Added = Add-CIPPImage -PartitionKey 'logo' -Data "$($BrandingConfig.logo)"
            $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'logoImageId' -Value $Added.id -Force
            $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'logoImageIds' -Value (ConvertTo-Json -InputObject @($Added.id) -Compress -AsArray) -Force
            $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'logo' -Value $null -Force
            $Migrated = $true
        } catch {
            Write-Warning "Failed to migrate branding logo to Images table: $($_.Exception.Message)"
        }
    }

    # Seed logoImageIds from a lone logoImageId
    $ExistingLogoIds = ConvertTo-CIPPCoverImageIdList -Value $BrandingConfig.logoImageIds
    if ($null -eq $ExistingLogoIds) { $ExistingLogoIds = [string[]]@() }
    if ($ExistingLogoIds.Count -eq 0 -and $BrandingConfig.logoImageId -and "$($BrandingConfig.logoImageId)" -ne '') {
        $ExistingLogoIds = @("$($BrandingConfig.logoImageId)")
        $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'logoImageIds' -Value (ConvertTo-Json -InputObject $ExistingLogoIds -Compress -AsArray) -Force
        $Migrated = $true
    }

    # Legacy coverUploads / coverImage -> Images / brandingCover
    $LegacyUploads = @()
    if ($BrandingConfig.coverUploads) {
        if ($BrandingConfig.coverUploads -is [string] -and "$($BrandingConfig.coverUploads)" -match '^data:image\/') {
            $LegacyUploads = @("$($BrandingConfig.coverUploads)")
        } else {
            $ParsedUploads = ConvertTo-CIPPCoverImageIdList -Value $BrandingConfig.coverUploads
            if ($null -eq $ParsedUploads) { $ParsedUploads = [string[]]@() }
            if ($ParsedUploads.Count -gt 0 -and $ParsedUploads[0] -match '^data:image\/') {
                $LegacyUploads = @($ParsedUploads | Where-Object { $_ -match '^data:image\/' })
            }
        }
    }
    if ($BrandingConfig.coverImage -and "$($BrandingConfig.coverImage)" -match '^data:image\/') {
        if ($LegacyUploads -notcontains "$($BrandingConfig.coverImage)") {
            $LegacyUploads = @("$($BrandingConfig.coverImage)") + $LegacyUploads
        }
    }

    $ExistingCoverIds = ConvertTo-CIPPCoverImageIdList -Value $BrandingConfig.coverImageIds
    if ($null -eq $ExistingCoverIds) { $ExistingCoverIds = [string[]]@() }
    $HasLegacyDataUrls = $LegacyUploads.Count -gt 0 -and $LegacyUploads[0] -match '^data:image\/'
    if ($HasLegacyDataUrls -and $ExistingCoverIds.Count -eq 0) {
        $NewCoverIds = [System.Collections.Generic.List[string]]::new()
        foreach ($Upload in $LegacyUploads) {
            try {
                $Added = Add-CIPPImage -PartitionKey 'brandingCover' -Data $Upload
                $NewCoverIds.Add($Added.id) | Out-Null
            } catch {
                Write-Warning "Failed to migrate branding cover to Images table: $($_.Exception.Message)"
            }
        }
        if ($NewCoverIds.Count -gt 0) {
            $SelectedCoverId = $null
            if ($BrandingConfig.coverImage -and "$($BrandingConfig.coverImage)" -match '^data:image\/') {
                $SelectedCoverId = $NewCoverIds[0]
            }
            $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'coverImageIds' -Value (ConvertTo-Json -InputObject @($NewCoverIds.ToArray()) -Compress -AsArray) -Force
            $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'coverImageId' -Value $SelectedCoverId -Force
            $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'coverImage' -Value $null -Force
            $BrandingConfig | Add-Member -MemberType NoteProperty -Name 'coverUploads' -Value '[]' -Force
            $Migrated = $true
            $ExistingCoverIds = @($NewCoverIds)
        }
    }

    if ($Migrated -and $PersistMigration) {
        $BrandingConfig.PartitionKey = 'BrandingSettings'
        $BrandingConfig.RowKey = 'BrandingSettings'
        foreach ($LegacyProp in @('logo', 'coverImage', 'coverUploads', 'logoUploads')) {
            if ($BrandingConfig.PSObject.Properties.Name -contains $LegacyProp) {
                $BrandingConfig | Add-Member -MemberType NoteProperty -Name $LegacyProp -Value $null -Force
            }
        }
        Add-CIPPAzDataTableEntity @Table -Entity $BrandingConfig -Force | Out-Null
    }

    $CoverStock = $BrandingConfig.coverStock
    if (-not $CoverStock -or $AllowedCoverStock -notcontains $CoverStock) {
        $CoverStock = $DefaultCoverStock
    }

    $LogoImageId = if ($BrandingConfig.logoImageId) { "$($BrandingConfig.logoImageId)" } else { $null }
    $CoverImageId = if ($BrandingConfig.coverImageId) { "$($BrandingConfig.coverImageId)" } else { $null }
    if ($LogoImageId -eq '') { $LogoImageId = $null }
    if ($CoverImageId -eq '') { $CoverImageId = $null }

    $LogoImageIds = ConvertTo-CIPPCoverImageIdList -Value $BrandingConfig.logoImageIds
    if ($null -eq $LogoImageIds) { $LogoImageIds = [string[]]@() }
    if ($LogoImageIds.Count -eq 0 -and $ExistingLogoIds.Count -gt 0) {
        $LogoImageIds = [string[]]@($ExistingLogoIds)
    }
    if ($LogoImageIds.Count -eq 0 -and $LogoImageId) {
        $LogoImageIds = [string[]]@($LogoImageId)
    }

    $CoverImageIds = ConvertTo-CIPPCoverImageIdList -Value $BrandingConfig.coverImageIds
    if ($null -eq $CoverImageIds) { $CoverImageIds = [string[]]@() }
    if ($CoverImageIds.Count -eq 0 -and $ExistingCoverIds.Count -gt 0) {
        $CoverImageIds = [string[]]@($ExistingCoverIds)
    }

    $LogoMap = @{}
    if ($LogoImageIds.Count -eq 1) {
        $OneLogo = Get-CIPPImage -PartitionKey 'logo' -Id ([string]$LogoImageIds[0])
        if ($OneLogo) {
            $LogoMap[[string]$LogoImageIds[0]] = $OneLogo
        }
    } elseif ($LogoImageIds.Count -gt 1) {
        $FetchedLogos = Get-CIPPImage -PartitionKey 'logo' -Id ([string[]]$LogoImageIds)
        if ($FetchedLogos -is [hashtable]) {
            $LogoMap = $FetchedLogos
        }
    }

    $ResolvedLogoIds = [System.Collections.Generic.List[string]]::new()
    $LogoUploads = [System.Collections.Generic.List[string]]::new()
    foreach ($Lid in $LogoImageIds) {
        if ($LogoMap -is [hashtable] -and $LogoMap.ContainsKey($Lid) -and $LogoMap[$Lid].data) {
            $ResolvedLogoIds.Add($Lid) | Out-Null
            $LogoUploads.Add($LogoMap[$Lid].data) | Out-Null
        }
    }
    $LogoImageIds = @($ResolvedLogoIds)
    if ($LogoImageId -and $LogoImageIds -notcontains $LogoImageId) {
        $LogoImageId = $null
    }

    $LogoData = $null
    if ($LogoImageId -and $LogoMap -is [hashtable] -and $LogoMap.ContainsKey($LogoImageId) -and $LogoMap[$LogoImageId].data) {
        $LogoData = $LogoMap[$LogoImageId].data
    } elseif ($BrandingConfig.logo -and "$($BrandingConfig.logo)" -match '^data:image\/' -and -not $LogoImageId) {
        $LogoData = "$($BrandingConfig.logo)"
    }

    $CoverMap = @{}
    if ($CoverImageIds.Count -eq 1) {
        $OneCover = Get-CIPPImage -PartitionKey 'brandingCover' -Id ([string]$CoverImageIds[0])
        if ($OneCover) {
            $CoverMap[[string]$CoverImageIds[0]] = $OneCover
        }
    } elseif ($CoverImageIds.Count -gt 1) {
        $Fetched = Get-CIPPImage -PartitionKey 'brandingCover' -Id ([string[]]$CoverImageIds)
        if ($Fetched -is [hashtable]) {
            $CoverMap = $Fetched
        }
    }

    $ResolvedCoverIds = [System.Collections.Generic.List[string]]::new()
    $CoverUploads = [System.Collections.Generic.List[string]]::new()
    foreach ($Cid in $CoverImageIds) {
        if ($CoverMap -is [hashtable] -and $CoverMap.ContainsKey($Cid) -and $CoverMap[$Cid].data) {
            $ResolvedCoverIds.Add($Cid) | Out-Null
            $CoverUploads.Add($CoverMap[$Cid].data) | Out-Null
        }
    }
    $CoverImageIds = @($ResolvedCoverIds)
    if ($CoverImageId -and $CoverImageIds -notcontains $CoverImageId) {
        $CoverImageId = $null
    }

    $CoverImageData = $null
    if ($CoverImageId -and $CoverMap -is [hashtable] -and $CoverMap.ContainsKey($CoverImageId) -and $CoverMap[$CoverImageId].data) {
        $CoverImageData = $CoverMap[$CoverImageId].data
    } elseif ($BrandingConfig.coverImage -and "$($BrandingConfig.coverImage)" -match '^data:image\/' -and -not $CoverImageId) {
        $CoverImageData = "$($BrandingConfig.coverImage)"
    }

    # Report chrome. A missing property means the setting predates this feature, so each falls back
    # to the behaviour reports had before it existed: footer and page numbers on, watermark off.
    # An unset secondaryColour stays empty rather than defaulting to a colour — the frontend reads
    # empty as 'use the primary', which keeps existing reports looking exactly as they did.
    $SecondaryColour = if ($BrandingConfig.secondaryColour) { "$($BrandingConfig.secondaryColour)" } else { '' }
    $FooterText = if ($BrandingConfig.footerText) { "$($BrandingConfig.footerText)" } else { '' }
    # The confidentiality note on the cover. Empty leaves each report's own wording in place —
    # several say something more specific than 'Confidential & Proprietary'.
    $CoverFooterText = if ($BrandingConfig.coverFooterText) { "$($BrandingConfig.coverFooterText)" } else { '' }
    $WatermarkText = if ($BrandingConfig.watermarkText) { "$($BrandingConfig.watermarkText)" } else { '' }
    # Per-role report colours — headings, body, footer, charts, cards and so on — as a
    # setting-name -> hex map. One JSON column rather than a property per role, so the frontend can
    # add a role without a backend change. Same tolerance as reportDefaults above: an unparseable
    # value is treated as unset, because a broken colour override is worth far less than the rest of
    # the branding, and every role falls back to the brand colour anyway.
    $RoleColours = [pscustomobject]@{}
    if ($BrandingConfig.roleColours) {
        try {
            $Parsed = ConvertFrom-Json -InputObject "$($BrandingConfig.roleColours)" -ErrorAction Stop
            if ($Parsed -is [pscustomobject]) { $RoleColours = $Parsed }
        } catch {
            Write-Warning "Ignoring unparseable branding roleColours: $($_.Exception.Message)"
        }
    }

    $ShowFooter = if ($null -eq $BrandingConfig.showFooter) { $true } else { [bool]$BrandingConfig.showFooter }
    $ShowPageNumbers = if ($null -eq $BrandingConfig.showPageNumbers) { $true } else { [bool]$BrandingConfig.showPageNumbers }
    $WatermarkEnabled = if ($null -eq $BrandingConfig.watermarkEnabled) { $true } else { [bool]$BrandingConfig.watermarkEnabled }

    # The gallery covers by id and name, without their data: what a picker elsewhere (an Infographic
    # page's background in the report builder) needs to offer them.
    $CoverNames = Get-CIPPImageNameMap -PartitionKey 'brandingCover'
    $CoverImages = @(foreach ($Cid in $CoverImageIds) {
            [pscustomobject]@{ id = [string]$Cid; name = if ($CoverNames.ContainsKey([string]$Cid)) { $CoverNames[[string]$Cid] } else { '' } }
        })

    return [pscustomobject]@{
        colour           = if ($BrandingConfig.colour) { $BrandingConfig.colour } else { '#F77F00' }
        secondaryColour  = $SecondaryColour
        logoImageId      = $LogoImageId
        logoImageIds     = [string[]]@($LogoImageIds)
        coverStock       = $CoverStock
        coverImageId     = $CoverImageId
        coverImageIds    = [string[]]@($CoverImageIds)
        logo             = $LogoData
        logoUploads      = [string[]]@($LogoUploads)
        coverImage       = $CoverImageData
        coverUploads     = [string[]]@($CoverUploads)
        coverImages      = $CoverImages
        footerText       = $FooterText
        coverFooterText  = $CoverFooterText
        showFooter       = $ShowFooter
        showPageNumbers  = $ShowPageNumbers
        watermarkText    = $WatermarkText
        watermarkEnabled = $WatermarkEnabled
        coverFade        = $null -eq $BrandingConfig.coverFade -or [bool]$BrandingConfig.coverFade
        reportDefaults   = $ReportDefaults
        roleColours      = $RoleColours
        # How reports print dates: dmy (4 December 2026), mdy (December 4, 2026) or iso (2026-12-04).
        dateFormat       = Get-CippReportDateFormat -Branding @{ dateFormat = $BrandingConfig.dateFormat }
        # Which of the tenant's names a report prints; 'alias' is the name CIPP shows, the old behaviour.
        tenantLabel      = if (@('alias', 'name', 'domain') -contains "$($BrandingConfig.tenantLabel)") { "$($BrandingConfig.tenantLabel)" } else { 'alias' }
        # Uploaded font families for headings and body text, by id; empty is the built-in Helvetica.
        headingFontId    = "$($BrandingConfig.headingFontId)"
        bodyFontId       = "$($BrandingConfig.bodyFontId)"
    }
}
