function Get-CIPPBaselineSettingVariable {
    <#
    .SYNOPSIS
        Finds the variable of a baseline definition that a compared property belongs to.
    .DESCRIPTION
        A difference names the property that was compared, such as 'allowedToCreateApps' or
        'items.3.mode'. The definition says which variable fills that property, either through
        its expected value ('%allowAppCreation%') or by carrying the same name. The variable
        holds the label and the choices the editor shows. Returns nothing when no variable fits.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Definition,
        [string]$Property
    )

    if (-not $Definition -or -not $Property) { return }
    # A position in a list is not part of the setting's name.
    $Name = $Property -replace '\[\d+\]', '' -replace '\.\d+(?=\.|$)', ''
    $Token = $Definition.expected.$Name
    if ($Token -is [string] -and $Token -match '^%(\w+)%$') {
        $Variable = $Definition.variables.($Matches[1])
        if ($Variable) { return $Variable }
    }
    $Definition.variables.(@($Name -split '\.')[-1])
}
