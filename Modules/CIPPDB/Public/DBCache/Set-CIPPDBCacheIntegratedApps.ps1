function Set-CIPPDBCacheIntegratedApps {
    <#
    .SYNOPSIS
        Caches a tenant's Integrated apps (Microsoft 365 admin center)

    .DESCRIPTION
        One collector, three typed writes serving the Integrated apps baselines:
        - deployed apps           -> IntegratedApps
        - blocked store apps      -> IntegratedAppsBlocked
        - org-wide app settings   -> IntegratedAppSettings (one row)
        - Exchange Outlook add-ins -> IntegratedAppsOutlook (Get-App -OrganizationApp)
        Empty results are written as empty sets: no deployed or blocked apps is real state.

    .PARAMETER TenantFilter
        The tenant to cache Integrated apps for

    .PARAMETER QueueId
        The queue ID to update with total tasks (optional)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [string]$QueueId
    )

    try {
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message 'Caching Integrated apps' -sev Debug

        $Deployed = @((Get-CIPPIntegratedApps -TenantFilter $TenantFilter -Type deployed).Apps)
        Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntegratedApps' -Data $Deployed -AddCount -ClearOnEmpty

        $Blocked = @((Get-CIPPIntegratedApps -TenantFilter $TenantFilter -Type blocked).Apps)
        Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntegratedAppsBlocked' -Data $Blocked -AddCount -ClearOnEmpty

        $Settings = (New-GraphGetRequest -uri 'https://admin.microsoft.com/fd/addins/api/v2/settings?keys=AreFirstPartyAppsAllowed,AreThirdPartyAppsAllowed,AreMicrosoftCertified3PAppsAllowed,AreLOBAppsAllowed' -tenantid $TenantFilter -scope 'https://admin.microsoft.com/.default' -NoPagination $true).settings
        $SettingsRow = [PSCustomObject]@{
            id                                 = 'settings'
            areFirstPartyAppsAllowed           = $Settings.areFirstPartyAppsAllowed
            areThirdPartyAppsAllowed           = $Settings.areThirdPartyAppsAllowed
            areMicrosoftCertified3PAppsAllowed = $Settings.areMicrosoftCertified3PAppsAllowed
            areLOBAppsAllowed                  = $Settings.areLOBAppsAllowed
        }
        Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntegratedAppSettings' -Data @($SettingsRow) -AddCount

        $Outlook = @(foreach ($App in @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-App' -cmdParams @{ OrganizationApp = $true })) {
                [PSCustomObject]@{
                    id                  = "$($App.AppId)"
                    appId               = "$($App.AppId)"
                    displayName         = $App.DisplayName
                    appVersion          = "$($App.AppVersion)"
                    providedTo          = "$($App.ProvidedTo)"
                    defaultStateForUser = "$($App.DefaultStateForUser)"
                    userList            = @(foreach ($Id in @($App.UserList)) { if ($Id) { "$Id" } })
                    enabled             = $App.Enabled
                    type                = "$($App.Type)"
                }
            })
        Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntegratedAppsOutlook' -Data $Outlook -AddCount -ClearOnEmpty

        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Cached Integrated apps: $($Deployed.Count) deployed, $($Blocked.Count) blocked, $($Outlook.Count) Outlook add-ins" -sev Debug
    } catch {
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Failed to cache Integrated apps: $($_.Exception.Message)" -sev Error
    }
}
