function Get-CIPPBaselineIntegratedAppsBlockedState {
    <#
    .SYNOPSIS
        Prepare hook for IntegratedAppsBlocked: is every selected store app blocked.
    .DESCRIPTION
        Compares the selected apps (titleIds) with the cached blocked list. Current.notBlocked lists the titles still
        installable; the apps themselves are carried as missingApps for the executor.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        $TenantFilter
    )

    $Selected = @(foreach ($App in @($Item.Variables.blockedApps)) {
            $Id = if ($App -is [string]) { $App } else { "$($App.value)" }
            if ($Id) { [PSCustomObject]@{ titleId = $Id; title = if ($App.label) { "$($App.label)" } else { $Id } } }
        })
    if ($Selected.Count -eq 0) { return @{ Current = $null; NoDataReason = 'no apps are selected to block'; ConfigError = $true } }

    $Blocked = @(Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type 'IntegratedAppsBlocked' -CollectorType 'IntegratedApps' -Fields 'titleId')
    if ($Blocked.Count -eq 0 -and -not (Test-CIPPBaselineCacheCollected -TenantFilter $TenantFilter -Type 'IntegratedAppsBlocked')) {
        return @{ Current = $null; NoDataReason = 'the integrated apps cache could not be collected for this tenant' }
    }
    $BlockedIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($Row in $Blocked) { if ($Row.titleId) { $null = $BlockedIds.Add("$($Row.titleId)") } }

    $Missing = @(foreach ($App in $Selected) { if (-not $BlockedIds.Contains($App.titleId)) { $App } })
    $Current = [PSCustomObject]@{ notBlocked = @(foreach ($App in $Missing) { $App.title }) }
    # Carried for the executor, not graded.
    $Current.PSObject.Properties.Add([psnoteproperty]::new('missingApps', $Missing))

    @{
        Expected = [PSCustomObject]@{ notBlocked = @() }
        Current  = $Current
    }
}
