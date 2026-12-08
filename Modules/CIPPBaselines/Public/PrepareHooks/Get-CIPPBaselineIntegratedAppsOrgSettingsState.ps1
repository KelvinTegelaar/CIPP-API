function Get-CIPPBaselineIntegratedAppsOrgSettingsState {
    <#
    .SYNOPSIS
        Prepare hook for IntegratedAppsOrgSettings: do the org-wide Integrated apps settings match.
    .DESCRIPTION
        Grades the four settings against the cached IntegratedAppSettings row. A switch the baseline has never saved
        takes its definition default (Microsoft's default). The settings that differ are carried as changes for the
        executor's PATCH.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        $TenantFilter
    )

    # variable -> (setting, default)
    $Map = [ordered]@{
        allowFirstPartyApps                  = @('areFirstPartyAppsAllowed', $true)
        allowThirdPartyApps                  = @('areThirdPartyAppsAllowed', $true)
        onlyMicrosoftCertifiedThirdPartyApps = @('areMicrosoftCertified3PAppsAllowed', $false)
        allowCustomApps                      = @('areLOBAppsAllowed', $true)
    }

    $Row = $null
    foreach ($Cached in (Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type 'IntegratedAppSettings' -CollectorType 'IntegratedApps')) { $Row = $Cached; break }
    if (-not $Row) { return @{ Current = $null; NoDataReason = 'the integrated apps settings could not be read for this tenant' } }

    $Expected = [ordered]@{}
    $Current = [ordered]@{}
    $Changes = [ordered]@{}
    foreach ($Variable in $Map.Keys) {
        $Setting = $Map[$Variable][0]
        $Value = $Item.Variables.$Variable
        $Want = if ($null -eq $Value -or "$Value" -eq '') { $Map[$Variable][1] } else { $Value -eq $true -or "$Value" -eq 'true' }
        $Have = $Row.$Setting -eq $true
        $Expected[$Setting] = $Want
        $Current[$Setting] = $Have
        if ($Want -ne $Have) { $Changes[$Setting] = $Want }
    }

    $CurrentObject = [PSCustomObject]$Current
    # Carried for the executor, not graded.
    $CurrentObject.PSObject.Properties.Add([psnoteproperty]::new('changes', $Changes))

    @{
        Expected = [PSCustomObject]$Expected
        Current  = $CurrentObject
    }
}
