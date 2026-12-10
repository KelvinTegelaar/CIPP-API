function Get-CIPPBaselineDisableTNEFState {
    <#
    .SYNOPSIS
        Prepare hook for DisableTNEF: remote domains whose TNEF setting differs from the baseline.
    .DESCRIPTION
        A blank TNEFEnabled leaves the choice to the sender's Outlook, so it offends whichever way
        the baseline is set. That is why read.rows cannot grade this: it reads blank as unreadable.

        The Default domain stays graded as TNEFEnabled, the shape this standard had when it only
        covered Default, so a deviation accepted on it before still holds. Every other domain is
        an offender.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($Item, $TenantFilter)

    $Wanted = $Item.Variables.tnefEnabled -eq $true
    $DefaultState = $Wanted
    $Offending = [System.Collections.Generic.List[string]]::new()
    $Targets = [System.Collections.Generic.List[object]]::new()
    $Total = 0
    foreach ($Domain in @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'ExoRemoteDomain' -Fields 'Identity', 'TNEFEnabled')) {
        if (-not $Domain.Identity) { continue }
        $Total++
        if ($Domain.Identity -eq 'Default') { $DefaultState = $Domain.TNEFEnabled }
        if ($Domain.TNEFEnabled -eq $Wanted) { continue }
        $Targets.Add([PSCustomObject]@{ id = "$($Domain.Identity)" })
        if ($Domain.Identity -ne 'Default') { $Offending.Add("$($Domain.Identity)") }
    }
    if ($Total -eq 0) { return @{ Current = $null } }

    $Offending.Sort([System.StringComparer]::OrdinalIgnoreCase)
    @{
        Current = [PSCustomObject]@{
            TNEFEnabled = $DefaultState
            offenders   = $Offending.ToArray()
            targets     = $Targets.ToArray()
        }
    }
}
