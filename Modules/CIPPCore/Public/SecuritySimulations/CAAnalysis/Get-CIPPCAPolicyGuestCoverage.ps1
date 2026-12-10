function Get-CIPPCAPolicyGuestCoverage {
    <#
    .SYNOPSIS
        Works out which guest and external user types a Conditional Access policy applies to.
    .DESCRIPTION
        Returns coverage (Full, Partial or None), fullTypes (guest types the policy applies to for every
        external organization) and partialTypes (guest types it applies to for only some external
        organizations, because its include or its exemption lists specific organizations). Individually
        listed users and groups are ignored: they never prove a whole guest type is covered.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Policy,
        [Parameter(Mandatory = $true)]
        [string[]]$GuestTypes
    )

    $Users = $Policy.conditions.users
    $Full = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $Partial = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    $IncludeUsers = @($Users.includeUsers)
    $Include = $Users.includeGuestsOrExternalUsers
    if ($IncludeUsers -contains 'All' -or $IncludeUsers -contains 'GuestsOrExternalUsers') {
        $Full.UnionWith($GuestTypes)
    } elseif ($null -ne $Include) {
        $Target = $Full
        if ("$($Include.externalTenants.membershipKind)" -eq 'enumerated') { $Target = $Partial }
        foreach ($Type in "$($Include.guestOrExternalUserTypes)" -split '\s*,\s*') { if ($Type) { [void]$Target.Add($Type) } }
    }

    $Exclude = $Users.excludeGuestsOrExternalUsers
    if (@($Users.excludeUsers) -contains 'GuestsOrExternalUsers') {
        $Full.Clear()
        $Partial.Clear()
    } elseif ($null -ne $Exclude) {
        $ListedOnly = "$($Exclude.externalTenants.membershipKind)" -eq 'enumerated'
        foreach ($Type in "$($Exclude.guestOrExternalUserTypes)" -split '\s*,\s*') {
            if (-not $Type) { continue }
            if ($ListedOnly) {
                if ($Full.Remove($Type)) { [void]$Partial.Add($Type) }
            } else {
                [void]$Full.Remove($Type)
                [void]$Partial.Remove($Type)
            }
        }
    }

    $Coverage = if ($Full.IsSupersetOf($GuestTypes)) { 'Full' } elseif ($Full.Count + $Partial.Count -gt 0) { 'Partial' } else { 'None' }
    [PSCustomObject]@{
        coverage     = $Coverage
        fullTypes    = [string[]]@($Full)
        partialTypes = [string[]]@($Partial)
    }
}
