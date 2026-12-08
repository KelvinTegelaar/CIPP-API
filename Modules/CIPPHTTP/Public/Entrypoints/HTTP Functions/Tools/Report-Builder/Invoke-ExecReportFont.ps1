function Invoke-ExecReportFont {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.AppSettings.ReadWrite
    .SYNOPSIS
        Add or delete a font family for PDF reports
    .DESCRIPTION
        UploadFont adds a family from its font files or from a zip of them, AddGoogleFont downloads one from
        Google Fonts, and DeleteFont removes one. Use ListReportFonts to list the families.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $Action = if ($Request.Body.Action) { $Request.Body.Action } else { $Request.Query.Action }

    if ($Action -notin 'UploadFont', 'AddGoogleFont', 'DeleteFont') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = [pscustomobject]@{ Results = 'Error: Invalid action specified' } })
    }
    # With AddGoogleFont, the family's name exactly as Google Fonts shows it, for example Open Sans.
    $GoogleFamily = "$($Request.Body.family)".Trim()
    if ($Action -eq 'AddGoogleFont' -and -not $GoogleFamily) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = [pscustomobject]@{ Results = 'Error: family is required.' } })
    }

    try {
        $FontTable = Get-CIPPTable -TableName 'ReportFonts'
        $ExistingFonts = @()
        if ($Action -ne 'DeleteFont') {
            $ExistingFonts = @(Get-CIPPAzDataTableEntity @FontTable -Filter "PartitionKey eq 'ReportFont'")
            if ($ExistingFonts.Count -ge 20) {
                throw [System.ArgumentException]::new('20 font families are already uploaded. Delete one before adding another.')
            }
        }

        # The family name shown in the font pickers. Optional with zip, where it defaults to the regular file's name.
        $FontName = "$($Request.Body.name)".Trim()
        $FontSource = 'Upload'
        $FaceBytes = [ordered]@{}
        $FaceNames = @('regular', 'bold', 'italic', 'boldItalic')

        switch ($Action) {
            'UploadFont' {
                if ($Request.Body.zip) {
                    # A zip of the family's TTF or OTF files as base64, 25 MB at most, instead of the four face fields.
                    $EncodedZip = "$($Request.Body.zip)" -replace '^data:[^,]*,', ''
                    $ZipBytes = $null
                    try { $ZipBytes = [Convert]::FromBase64String($EncodedZip) } catch { $ZipBytes = $null }
                    if ($null -eq $ZipBytes) { throw [System.ArgumentException]::new('The zip file could not be read.') }
                    if ($ZipBytes.Length -gt 25MB) {
                        throw [System.ArgumentException]::new('The zip file is larger than 25 MB. Upload the four font files individually instead.')
                    }
                    $ZipStream = [System.IO.MemoryStream]::new($ZipBytes, $false)
                    $Archive = $null
                    try {
                        try {
                            $Archive = [System.IO.Compression.ZipArchive]::new($ZipStream, [System.IO.Compression.ZipArchiveMode]::Read)
                        } catch {
                            throw [System.ArgumentException]::new('The file is not a zip file CIPP can open. Upload the four font files individually instead.')
                        }

                        $FontEntries = [System.Collections.Generic.List[object]]::new()
                        $StaticEntries = [System.Collections.Generic.List[object]]::new()
                        foreach ($Entry in $Archive.Entries) {
                            if ($Entry.Name -notmatch '\.(ttf|otf)$' -or $Entry.Name -match 'VariableFont|\[|^\._') { continue }
                            $FontEntries.Add($Entry)
                            if ($Entry.FullName -match '(^|[/\\])static[/\\]') { $StaticEntries.Add($Entry) }
                        }
                        if ($StaticEntries.Count -gt 0) { $FontEntries = $StaticEntries }

                        foreach ($Face in $FaceNames) {
                            $Chosen = $null
                            foreach ($Entry in $FontEntries) {
                                if ($Entry.Name -match "-$Face\.(ttf|otf)`$" -and ($null -eq $Chosen -or $Entry.Name.Length -lt $Chosen.Name.Length)) { $Chosen = $Entry }
                            }
                            if ($null -eq $Chosen) { continue }
                            if ($Face -eq 'regular' -and -not $FontName) { $FontName = ($Chosen.Name -replace '-Regular\.(ttf|otf)$', '').Replace('_', ' ').Trim() }
                            # Checked before the file is unpacked, and no more than this is read.
                            if ($Chosen.Length -gt 5MB) { throw [System.ArgumentException]::new("The $Face font file in the zip is larger than 5 MB.") }
                            $Bytes = [byte[]]::new($Chosen.Length)
                            $EntryStream = $null
                            try {
                                $EntryStream = $Chosen.Open()
                                $EntryStream.ReadExactly($Bytes, 0, $Bytes.Length)
                            } catch {
                                throw [System.ArgumentException]::new("The $Face font file in the zip could not be read.")
                            } finally {
                                if ($EntryStream) { $EntryStream.Dispose() }
                            }
                            $FaceBytes[$Face] = $Bytes
                        }
                    } finally {
                        if ($Archive) { $Archive.Dispose() }
                        $ZipStream.Dispose()
                    }
                    if (-not $FaceBytes.Contains('regular')) {
                        throw [System.ArgumentException]::new('The zip file has no regular static font file (a file ending in -Regular.ttf or -Regular.otf). This usually means it only contains a variable font, which cannot be used.')
                    }
                } else {
                    # Each face as a base64 TTF or OTF file, 5 MB at most. regular is required; bold, italic and boldItalic are optional.
                    $FaceData = [ordered]@{ regular = $Request.Body.regular; bold = $Request.Body.bold; italic = $Request.Body.italic; boldItalic = $Request.Body.boldItalic }
                    foreach ($Face in $FaceData.Keys) {
                        $Encoded = "$($FaceData[$Face])" -replace '^data:[^,]*,', ''
                        if (-not $Encoded) {
                            if ($Face -eq 'regular') { throw [System.ArgumentException]::new('The regular font file is required.') }
                            continue
                        }
                        $Bytes = $null
                        try { $Bytes = [Convert]::FromBase64String($Encoded) } catch { $Bytes = $null }
                        $FaceBytes[$Face] = $Bytes
                    }
                }
            }
            'AddGoogleFont' {
                $FontName = $GoogleFamily
                $FontSource = 'Google Fonts'
                $EncodedFamily = [uri]::EscapeDataString($FontName).Replace('%20', '+')
                $Css = $null
                # Google refuses the whole request when the family lacks one of the styles asked for.
                foreach ($Styles in @(':ital,wght@0,400;0,700;1,400;1,700', ':wght@400;700', '')) {
                    $CssResponse = $null
                    try {
                        # A plain user agent is answered with TTF links; a browser's gets WOFF2.
                        $CssResponse = Invoke-WebRequest -Uri "https://fonts.googleapis.com/css2?family=$EncodedFamily$Styles" -UserAgent 'CIPP' -SkipHttpErrorCheck -MaximumRedirection 0 -ErrorAction Stop
                    } catch {
                        throw "CIPP could not reach Google Fonts. $($_.Exception.Message)"
                    }
                    if ($CssResponse.StatusCode -eq 200) { $Css = "$($CssResponse.Content)"; break }
                    if ($CssResponse.StatusCode -ne 400) { throw "CIPP could not reach Google Fonts. It answered with status $([int]$CssResponse.StatusCode)." }
                }
                if (-not $Css) {
                    throw [System.Management.Automation.ItemNotFoundException]::new("'$FontName' was not found on Google Fonts. The name must match exactly, for example Open Sans.")
                }

                $GoogleFaces = @{ 'normal/400' = 'regular'; 'normal/700' = 'bold'; 'italic/400' = 'italic'; 'italic/700' = 'boldItalic' }
                $FaceUrls = @{}
                foreach ($Block in [regex]::Matches($Css, '@font-face\s*\{([^}]*)\}')) {
                    $Rule = $Block.Groups[1].Value
                    if ($Rule -notmatch 'src:\s*url\(([^)]+)\)') { continue }
                    $FaceUrl = $Matches[1].Trim().Trim("'", '"')
                    if (-not $FaceUrl.StartsWith('https://fonts.gstatic.com/', [System.StringComparison]::Ordinal)) {
                        throw 'Google Fonts returned a download address CIPP does not trust, so the font was not added.'
                    }
                    if ($Rule -notmatch 'font-style:\s*(\w+)') { continue }
                    $FaceStyle = $Matches[1]
                    if ($Rule -notmatch 'font-weight:\s*(\d+)') { continue }
                    $FaceName = $GoogleFaces["$FaceStyle/$($Matches[1])"]
                    if ($FaceName -and -not $FaceUrls[$FaceName]) { $FaceUrls[$FaceName] = $FaceUrl }
                }
                if (-not $FaceUrls['regular']) {
                    throw [System.ArgumentException]::new("'$FontName' has no regular style on Google Fonts, so it cannot be used for reports.")
                }
                foreach ($Face in $FaceNames) {
                    if (-not $FaceUrls[$Face]) { continue }
                    $FontResponse = $null
                    try {
                        $FontResponse = Invoke-WebRequest -Uri $FaceUrls[$Face] -UserAgent 'CIPP' -MaximumRedirection 0 -ErrorAction Stop
                    } catch {
                        throw "CIPP could not reach Google Fonts. $($_.Exception.Message)"
                    }
                    # ponytail: size is checked after the download; fonts.gstatic.com is the only host fetched.
                    if ($FontResponse.Content -is [byte[]]) { $FaceBytes[$Face] = $FontResponse.Content } else { $FaceBytes[$Face] = $null }
                }
            }
            'DeleteFont' {
                # The font family's id, as ListReportFonts returns it.
                $FontId = "$($Request.Body.id)".Trim()
                $Family = if ([guid]::TryParse($FontId, [ref][guid]::Empty)) { Get-CIPPAzDataTableEntity @FontTable -Filter "PartitionKey eq 'ReportFont' and RowKey eq '$FontId'" }
                if (-not $Family) {
                    throw [System.Management.Automation.ItemNotFoundException]::new('Font family not found.')
                }

                # Branding that uses the family goes back to the built-in font rather than blocking the delete.
                $ConfigTable = Get-CIPPTable -TableName Config
                $ClearedFrom = [System.Collections.Generic.List[string]]::new()
                $BrandingRows = Get-CIPPAzDataTableEntity @ConfigTable -Filter "PartitionKey eq 'BrandingSettings' or PartitionKey eq 'BrandingPresets'"
                foreach ($Row in $BrandingRows) {
                    $UsesFont = $false
                    foreach ($FontField in @('headingFontId', 'bodyFontId')) {
                        if ("$($Row.$FontField)" -eq $FontId) {
                            $Row.$FontField = ''
                            $UsesFont = $true
                        }
                    }
                    if (-not $UsesFont) { continue }
                    Add-CIPPAzDataTableEntity @ConfigTable -Entity $Row -Force | Out-Null
                    $ClearedFrom.Add($(if ($Row.PartitionKey -eq 'BrandingPresets') { "the '$($Row.name)' preset" } else { 'the default branding' }))
                }

                foreach ($Face in "$($Family.faces)".Split(',')) {
                    $null = New-CIPPAzStorageRequest -Service 'blob' -Resource "report-fonts/$FontId/$Face" -Method 'DELETE' -ErrorAction SilentlyContinue
                }
                Remove-CIPPAzDataTableEntity @FontTable -Entity $Family

                Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "Deleted report font family '$($Family.name)' ($FontId)" -Sev 'Info'
                $Results = "Successfully deleted font family '$($Family.name)'"
                if ($ClearedFrom.Count -gt 0) {
                    $Results = "$Results. It was in use by $($ClearedFrom -join ', '), which now use the built-in Helvetica."
                }
            }
        }

        if ($Action -in 'UploadFont', 'AddGoogleFont') {
            if (-not $FontName) { throw [System.ArgumentException]::new('Font name is required.') }
            if ($FontName.Length -gt 64) { throw [System.ArgumentException]::new('Font name must be 64 characters or fewer.') }
            if ($ExistingFonts.Where({ "$($_.name)" -eq $FontName }).Count -gt 0) {
                throw [System.ArgumentException]::new("A font family named '$FontName' already exists.")
            }

            $TotalBytes = 0
            # Every face is checked before anything is stored, so a refused file leaves nothing behind.
            foreach ($Face in $FaceBytes.Keys) {
                $Bytes = $FaceBytes[$Face]
                $Reason = if ($null -eq $Bytes) { 'The file could not be read.' } elseif ($Bytes.Length -gt 5MB) { 'The file is larger than 5 MB.' } else { [CIPP.Reporting.ReportFonts]::Validate($Bytes) }
                if ($Reason) { throw [System.ArgumentException]::new("The $Face font file was not accepted. $Reason") }
                $TotalBytes = $TotalBytes + $Bytes.Length
            }

            $FontId = (New-Guid).Guid
            $UploadedBy = try { ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { '' }
            try {
                $Containers = New-CIPPAzStorageRequest -Service 'blob' -Component 'list' -ErrorAction Stop
                if (-not ($Containers | Where-Object { $_.Name -eq 'report-fonts' })) {
                    $null = New-CIPPAzStorageRequest -Service 'blob' -Resource 'report-fonts' -Method 'PUT' -QueryParams @{ restype = 'container' } -ErrorAction Stop
                }
                foreach ($Face in $FaceBytes.Keys) {
                    $null = New-CIPPAzStorageRequest -Service 'blob' -Resource "report-fonts/$FontId/$Face" -Method 'PUT' -ContentType 'application/octet-stream' -Body $FaceBytes[$Face] -ErrorAction Stop
                }
                Add-CIPPAzDataTableEntity @FontTable -Force -Entity @{
                    PartitionKey = 'ReportFont'
                    RowKey       = $FontId
                    name         = $FontName
                    faces        = @($FaceBytes.Keys) -join ','
                    totalBytes   = [int64]$TotalBytes
                    source       = $FontSource
                    # Changes whenever the family's files change; reports cache a loaded font by it.
                    version      = (New-Guid).Guid
                    uploadedBy   = "$UploadedBy"
                    uploadedDate = [DateTime]::UtcNow.ToString('o')
                } | Out-Null
            } catch {
                # A family is all or nothing: files without their row would never be listed or cleaned up.
                foreach ($Face in $FaceBytes.Keys) {
                    $null = New-CIPPAzStorageRequest -Service 'blob' -Resource "report-fonts/$FontId/$Face" -Method 'DELETE' -ErrorAction SilentlyContinue
                }
                throw "The font family could not be stored. $($_.Exception.Message)"
            }

            Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "Added report font family '$FontName' ($FontId) from $FontSource" -Sev 'Info'
            $Results = "Successfully added font family '$FontName'"
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Results = "Error: $($_.Exception.Message)"
        if ([int]$StatusCode -ge 500) {
            Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "Report font $Action failed: $($_.Exception.Message)" -Sev 'Error'
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = [pscustomobject]@{ Results = $Results }
        })
}
