function Get-CIPPDlpUncopiedSetting {
    <#
    .SYNOPSIS
        Name the settings of a live DLP policy or rule that a template cannot copy.
    .DESCRIPTION
        A setting counts when its value is not empty (null, blank text, an empty list, or JSON text whose members are all
        empty) and not the plain value in CaptureDefaults. A name in the carried list counts only when CaptureNotCarried
        holds it. By default every property is checked, so a property CIPP does not know counts too, except CaptureIgnored
        and Microsoft's type annotations. With -KnownOnly only the names in CaptureUncopied are checked.
    .PARAMETER Copilot
        The policy, or the rule's policy, is a Copilot policy whose Locations a template carries
        (ConvertTo-CIPPDlpPolicyParams keeps them): Locations, EnforcementPlanes, RestrictAccess and RestrictWebGrounding
        are then carried and do not count.
    .PARAMETER Item
        The policy or rule as Microsoft returns it.
    .PARAMETER Carried
        The names a template carries for this kind of item, as a set (PolicyLookup or RuleLookup).
    .OUTPUTS
        The names of the settings that count.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Item,
        [Parameter(Mandatory)] $Carried,
        [switch] $KnownOnly,
        [switch] $Copilot
    )

    $Fields = Get-CIPPDlpComplianceFieldList
    $Names = if ($KnownOnly) { $Fields.CaptureUncopied } else { foreach ($Property in $Item.PSObject.Properties) { $Property.Name } }
    foreach ($Name in $Names) {
        if ($Copilot -and $Name -in $Fields.CopilotSettings) { continue }
        if ($Carried.Contains($Name)) {
            if (-not $Fields.CaptureNotCarried.Contains($Name)) { continue }
        } elseif ($Fields.CaptureIgnored.Contains($Name) -or (-not $KnownOnly -and ($Name -like '*@odata*' -or $Name -like '*data.type*'))) {
            continue
        }
        $Raw = $Item.$Name
        if ($null -eq $Raw) { continue }
        $Value = $Raw
        if ($Value -is [string] -and $Value -match '^\s*[\[{]') {
            $Value = try { [CIPP.CippJson]::ConvertFromJson($Value) } catch { $Raw }
        }
        $Present = @(foreach ($Entry in @($Value)) {
                if ($null -eq $Entry -or ($Entry -is [string] -and [string]::IsNullOrWhiteSpace($Entry))) { continue }
                if ($Entry -is [System.Management.Automation.PSCustomObject]) {
                    foreach ($Member in $Entry.PSObject.Properties) { foreach ($Part in @($Member.Value)) { if ($null -ne $Part -and "$Part" -ne '') { $Member.Name } } }
                    continue
                }
                $Entry
            })
        if ($Present.Count -eq 0) { continue }
        if ($Fields.CaptureDefaults.ContainsKey($Name) -and [string]$Raw -eq [string]$Fields.CaptureDefaults[$Name]) { continue }
        if ($Name -eq 'DisplayName' -and [string]$Raw -eq [string]$Item.Name) { continue }
        $Name
    }
}
