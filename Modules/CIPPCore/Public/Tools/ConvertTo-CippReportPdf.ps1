function ConvertTo-CippReportPdf {
    <#
    .SYNOPSIS
        Render a report component tree to PDF bytes server-side.
    .DESCRIPTION
        Thin wrapper over the CIPPSharp component kit ([CIPP.Reporting.ReportPdf]::Render), which is
        loaded with CIPPCore via RequiredAssemblies. Takes the declarative component tree (Report
        Builder blocks, or a fixed report's composed component nodes), the resolved branding, and the
        %variable% values, and returns the finished PDF as a byte array. All layout lives in the shared
        component kit - callers never touch OfficeIMO.
    .PARAMETER Blocks
        The component tree: an array of block/component nodes, or a JSON string of the same.
    .PARAMETER Branding
        Branding settings as an object or JSON string. Omit it to render against the tenant/global
        branding settings, or name a preset with -BrandingPresetId (a missing preset falls back to the
        settings, so a report is always branded).
    .PARAMETER Variables
        %variable% values for footer/watermark/cover text, as a hashtable or JSON string.
    .PARAMETER TenantName
        Client name shown on the cover and available as %tenantname%.
    .PARAMETER ReportName
        Report title shown on the cover and in the page header.
    .PARAMETER GeneratedOn
        Human-readable generation date shown on the cover / available as %reportdate%. Defaults to today
        in the instance's timezone (CIPP_TIMEZONE), not the container's UTC clock.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory = $true)]$Blocks,
        $Branding,
        [string]$BrandingPresetId,
        $Variables,
        [string]$TenantName = 'Organization',
        [string]$ReportName = 'Report',
        [string]$GeneratedOn,
        [string]$PageSize = 'A4',
        [switch]$Landscape,
        # The tenant whose %variables% (global + tenant custom vars + built-ins like %cippurl%) resolve
        # the branding footer/watermark and cover text. Omit to skip variable replacement.
        [string]$TenantFilter
    )

    if ($null -eq $Branding) {
        $Branding = try {
            $Preset = if ($BrandingPresetId) { Get-CIPPBrandingPreset -Id $BrandingPresetId | Select-Object -First 1 }
            if ($Preset) { $Preset } else { Get-CIPPBrandingSettings }
        } catch { @{} }
    }

    # The client prints the viewer's date; the server prints today in the instance's timezone (set at
    # warmup from the configured or region timezone), else UTC.
    if (-not $PSBoundParameters.ContainsKey('GeneratedOn')) {
        $Zone = try { [TimeZoneInfo]::FindSystemTimeZoneById([string]$env:CIPP_TIMEZONE) } catch { [TimeZoneInfo]::Utc }
        $GeneratedOn = Format-CippReportDate -Date ([TimeZoneInfo]::ConvertTime([DateTimeOffset]::UtcNow, $Zone)) -DateFormat (Get-CippReportDateFormat -Branding ($Branding -is [string] ? ($Branding | ConvertFrom-Json) : $Branding))
    }

    # An Infographic page can use a cover from the branding gallery ('gallery:<id>', as the report
    # builder stores it); the renderer takes image bytes, so the image is read here. An image that is
    # gone leaves the page's plain background rather than failing the report.
    if ($Blocks -isnot [string]) {
        foreach ($Block in @($Blocks)) {
            $HeroImage = [string]$Block.heroImage
            if ($Block.type -ne 'hero' -or $HeroImage -notlike 'gallery:*') { continue }
            $Image = try { Get-CIPPImage -PartitionKey 'brandingCover' -Id $HeroImage.Substring(8) } catch { $null }
            $Resolved = if ($Image.data) { [string]$Image.data } else { '' }
            if ($Block -is [System.Collections.IDictionary]) { $Block['heroImage'] = $Resolved }
            else { $Block | Add-Member -NotePropertyName 'heroImage' -NotePropertyValue $Resolved -Force }
        }
    }

    # Uploaded heading and body fonts. The renderer takes a key per family version, so a family's files
    # are read once per process. A font that cannot be loaded leaves the built-in one, never a failed report.
    $FontSource = if ($Branding -is [string]) { try { $Branding | ConvertFrom-Json } catch { $null } } else { $Branding }
    $FontKeys = @{}
    foreach ($FontId in @([string]$FontSource.headingFontId, [string]$FontSource.bodyFontId | Select-Object -Unique)) {
        if (-not $FontId) { continue }
        try {
            if (-not [guid]::TryParse($FontId, [ref][guid]::Empty)) { throw 'the font id is not valid.' }
            $FontTable = Get-CIPPTable -TableName 'ReportFonts'
            $Family = Get-CIPPAzDataTableEntity @FontTable -Filter "PartitionKey eq 'ReportFont' and RowKey eq '$FontId'"
            if (-not $Family) { throw 'the font family no longer exists.' }
            $FontKey = '{0}:{1}' -f $FontId, $Family.version
            if (-not [CIPP.Reporting.ReportFonts]::IsRegistered($FontKey)) {
                $Faces = @{}
                foreach ($Face in "$($Family.faces)".Split(',')) {
                    $Faces[$Face] = (New-CIPPAzStorageRequest -Service 'blob' -Resource "report-fonts/$FontId/$Face" -ErrorAction Stop).Bytes
                }
                [CIPP.Reporting.ReportFonts]::Register($FontKey, $Faces['regular'], $Faces['bold'], $Faces['italic'], $Faces['boldItalic'])
            }
            $FontKeys[$FontId] = $FontKey
        } catch {
            Write-LogMessage -API 'Reports' -tenant ($TenantFilter ? $TenantFilter : 'Global') -message "A report font could not be loaded, so '$ReportName' used the built-in font: $($_.Exception.Message)" -sev 'Warning'
        }
    }

    # Accept objects or pre-serialised JSON for each structured input.
    $BlocksJson = if ($Blocks -is [string]) { $Blocks } else { ConvertTo-Json -InputObject @($Blocks) -Depth 20 -Compress }
    $BrandingJson = if ($null -eq $Branding) { '{}' } elseif ($Branding -is [string]) { $Branding } else { ConvertTo-Json -InputObject $Branding -Depth 10 -Compress }
    $VariablesJson = if ($null -eq $Variables) { '{}' } elseif ($Variables -is [string]) { $Variables } else { ConvertTo-Json -InputObject $Variables -Depth 5 -Compress }
    if ($FontKeys.Count -gt 0) {
        $BrandingMap = ConvertFrom-Json -InputObject $BrandingJson -AsHashtable
        $BrandingMap['headingFont'] = [string]$FontKeys[[string]$FontSource.headingFontId]
        $BrandingMap['bodyFont'] = [string]$FontKeys[[string]$FontSource.bodyFontId]
        $BrandingJson = ConvertTo-Json -InputObject $BrandingMap -Depth 10 -Compress
    }

    # Resolve CIPP %variables% (%cippurl%, %tenantname%, custom CippReplacemap vars, ...) through the one
    # central replacement script, JSON-escaped so a value splices safely into these serialized strings.
    # The branding footer/watermark and cover text carry these tokens; unknown tokens are left as written
    # for the component kit to substitute (report-specific vars like %footerlabel%). No-op without a tenant.
    if (-not [string]::IsNullOrWhiteSpace($TenantFilter)) {
        # %tenantname% names the tenant the way the report does (the branding's tenantLabel, resolved
        # by the caller into -TenantName) rather than the way the tenant cache does, so a footer and
        # the cover agree. Substituted before the general replacement, which would use the cache.
        if ($PSBoundParameters.ContainsKey('TenantName')) {
            $EscapedName = (ConvertTo-Json -InputObject $TenantName -Compress).Trim('"')
            $BrandingJson = [regex]::Replace($BrandingJson, '%tenantname%', $EscapedName, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        }
        $BrandingJson = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $BrandingJson -EscapeForJson
        $VariablesJson = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $VariablesJson -EscapeForJson
    }

    # Unary comma: return the byte[] as a single object so PowerShell does not unroll it into a stream
    # of bytes (which would reach callers as object[] and only work by implicit coercion).
    return , [CIPP.Reporting.ReportPdf]::Render(
        $BlocksJson, $BrandingJson, $VariablesJson,
        $TenantName, $ReportName, $GeneratedOn,
        $PageSize, [bool]$Landscape
    )
}
