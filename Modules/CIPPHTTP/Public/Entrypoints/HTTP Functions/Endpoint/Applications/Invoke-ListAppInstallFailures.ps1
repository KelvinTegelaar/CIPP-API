function Invoke-ListAppInstallFailures {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Endpoint.Application.Read
    .SYNOPSIS
        Lists failed Intune app installs with the error Intune reported.
    .DESCRIPTION
        Lists failed Intune app installs, one row per app and device, with the error code and text Intune reported. Reads the app install status report data that is synced nightly, which holds up to 50 failed devices per app. Supports AllTenants.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Query.tenantFilter

    try {
        $ByTenant = Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntuneAppInstallStatusAggregate' -ByTenant
        # A synced tenant without apps has a count row and no data rows: that is an empty list, not a missing report
        if ($TenantFilter -ne 'AllTenants' -and -not $ByTenant.PSBase.Count -and -not @(Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntuneAppInstallStatusAggregate' -CountsOnly)) {
            throw [System.Management.Automation.ItemNotFoundException]::new('No app install status is stored for this tenant yet. Sync the report data first.')
        }
        $Body = @(foreach ($Tenant in $ByTenant.PSBase.Keys) {
                foreach ($Row in $ByTenant[$Tenant]) {
                    $App = try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                    if ([int]$App.failedDeviceCount -le 0) { continue }
                    # A failing app whose devices were not collected still gets one row, so it is not hidden
                    $Devices = if ($App.failedDevices) { $App.failedDevices } else { [pscustomobject]@{ errorText = 'The failed devices were not collected for this app. Open the app to see them.' } }
                    foreach ($Device in $Devices) {
                        [PSCustomObject]@{
                            Tenant              = $Tenant
                            # Device id and name keep the names the Intune device actions read
                            id                  = $Device.deviceId
                            deviceName          = $Device.deviceName
                            userPrincipalName   = $Device.userPrincipalName
                            appId               = $App.id
                            appName             = $App.displayName
                            appVersion          = $App.appVersion
                            platform            = $App.platform
                            errorCode           = $Device.errorCode
                            errorText           = $Device.errorText
                            errorReported       = [bool]$Device.errorCode
                            appFailedDevices    = [int]$App.failedDeviceCount
                            appFailedPercentage = [math]::Round([double]$App.failedDevicePercentage, 1)
                        }
                    }
                }
            })
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Body = @{ Results = $_.Exception.Message }
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
