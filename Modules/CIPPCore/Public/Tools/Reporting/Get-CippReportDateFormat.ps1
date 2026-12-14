function Get-CippReportDateFormat {
    <#
    .SYNOPSIS
        The date pattern a report prints, as the branding decides.
    .DESCRIPTION
        A pattern of day, month and year tokens such as 'D MMMM YYYY' (the default), 'MMMM D, YYYY',
        'YYYY-MM-DD' or 'DD.MM.YYYY'. A preset's choice wins over the global setting when a preset id
        is given, as the rest of the branding resolves. Anything that is not a usable pattern falls
        back to the default.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [string]$BrandingPresetId,
        # Already-resolved branding, when the caller has it; otherwise the preset or global settings are read.
        $Branding
    )

    if ($null -eq $Branding) {
        $Branding = try {
            $Preset = if ($BrandingPresetId) { Get-CIPPBrandingPreset -Id $BrandingPresetId -SkipImageData | Select-Object -First 1 }
            if ($Preset) { $Preset } else { Get-CIPPBrandingSettings }
        } catch { $null }
    }
    $DateFormat = ([string]$Branding.dateFormat).Trim()
    # Day, month and year tokens and plain separators only, each of the three present.
    $Valid = $DateFormat.Length -le 30 -and $DateFormat -cmatch '^(?:(?:[Yy]{4}|[Yy]{2})(?![Yy])|M{1,4}(?!M)|[Dd]{1,2}(?![Dd])|[ ,./-])+$' -and
    $DateFormat -match 'y' -and $DateFormat -cmatch 'M' -and $DateFormat -match 'd'
    if ($Valid) { $DateFormat } else { 'D MMMM YYYY' }
}
