function Set-CIPPDBCacheIntuneAppInstallStatus {
    <#
    .SYNOPSIS
        Caches per-application install status counts from the AppInstallStatusAggregate
        export submitted earlier.

    .DESCRIPTION
        The AppInstallStatusAggregate report is the only tenant-wide app install report Intune
        exposes without a per-app filter, so it carries rollup counts (FailedDeviceCount etc.)
        rather than per-device detail. Apps with failed installs get their failed devices and error
        codes from the per-app device report. Get-CIPPAlertIntunePolicyConflicts reads the cached
        rows to flag applications that are failing to install.

    .PARAMETER TenantFilter
        The tenant to cache app install status for.

    .PARAMETER QueueId
        Optional queue ID for progress tracking.

    .PARAMETER WaitForExport
        Keep polling until Intune has finished the export instead of leaving it for the next run.
        Set for an on-demand sync, where nothing else comes back to read the export for hours.
        Throws when the export is not cached, so the sync's queue does not report a success that
        changed nothing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [string]$QueueId,
        [switch]$WaitForExport,
        # Intune takes 2-4 minutes even for an empty export
        [int]$WaitSeconds = 480,
        [int]$PollSeconds = 20
    )

    $Export = $null
    try {
        # The first call submits the export when none is pending; the later ones poll it
        $Export = Get-CIPPIntuneReportExportJob -TenantFilter $TenantFilter -ReportName 'AppInstallStatusAggregate'
        if ($WaitForExport) {
            $Deadline = [datetime]::UtcNow.AddSeconds($WaitSeconds)
            while (-not $Export -and [datetime]::UtcNow -lt $Deadline) {
                Start-Sleep -Seconds $PollSeconds
                $Export = Get-CIPPIntuneReportExportJob -TenantFilter $TenantFilter -ReportName 'AppInstallStatusAggregate'
            }
            if (-not $Export) { throw "Intune had not finished the export after $WaitSeconds seconds. Sync again in a few minutes to read it." }
        }
        if (-not $Export) { return }

        # Rows stream off the export download, so only the rollup rows are ever held.
        $AppStatuses = Get-CIPPIntuneReportExportRows -Url $Export.Url | ForEach-Object {
            $Row = $_
            if (-not $Row.ApplicationId) { return }
            [pscustomobject]@{
                id                        = $Row.ApplicationId
                displayName               = $Row.DisplayName
                publisher                 = $Row.Publisher
                platform                  = $Row.AppPlatform ?? $Row.Platform
                appVersion                = $Row.AppVersion
                installedDeviceCount      = [int]($Row.InstalledDeviceCount ?? 0)
                failedDeviceCount         = [int]($Row.FailedDeviceCount ?? 0)
                failedUserCount           = [int]($Row.FailedUserCount ?? 0)
                pendingInstallDeviceCount = [int]($Row.PendingInstallDeviceCount ?? 0)
                notInstalledDeviceCount   = [int]($Row.NotInstalledDeviceCount ?? 0)
                failedDevicePercentage    = [double]($Row.FailedDevicePercentage ?? 0)
                failedDevices             = $null
            }
        }
        $AppStatuses = @($AppStatuses)

        foreach ($AppStatus in $AppStatuses) {
            if ($AppStatus.failedDeviceCount -le 0) { continue }
            try {
                # One page per app: the alert names a few devices, the app's install status page lists the rest
                $FailedRows = Get-CIPPIntuneReportRows -TenantFilter $TenantFilter -Uri 'https://graph.microsoft.com/beta/deviceManagement/reports/retrieveDeviceAppInstallationStatusReport' -Filter "(ApplicationId eq '$($AppStatus.id)') and (InstallState eq '2')" -OrderBy @() -MaxRows 50
                # A device can fail twice: once in system context without a user and once for its user
                $ByDevice = [ordered]@{}
                foreach ($Row in $FailedRows) {
                    if (-not $Row.DeviceId -or ($ByDevice.Contains($Row.DeviceId) -and -not $Row.UserPrincipalName)) { continue }
                    $ByDevice[$Row.DeviceId] = [pscustomobject]@{
                        deviceId          = $Row.DeviceId
                        deviceName        = $Row.DeviceName
                        userPrincipalName = $Row.UserPrincipalName
                        errorCode         = $Row.HexErrorCode
                        errorText         = $Row.AppInstallStateDetails_loc
                    }
                }
                $AppStatus.failedDevices = @($ByDevice.Values)
            } catch {
                $ErrorMessage = Get-CippException -Exception $_
                Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Failed to read failed devices for app $($AppStatus.displayName): $($ErrorMessage.NormalizedError)" -sev Warning -LogData $ErrorMessage
            }
        }

        # A tenant whose last app was removed exports no rows, which must clear the previous run's apps
        Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntuneAppInstallStatusAggregate' -Data $AppStatuses -AddCount -ClearOnEmpty
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Cached $($AppStatuses.Count) app install status rows from export $($Export.JobId)" -sev Info
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Failed to cache app install status: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        if ($WaitForExport) { throw }
    } finally {
        if ($Export) {
            $JobsTable = Get-CIPPTable -tablename 'IntuneReportJobs'
            Remove-CIPPAzDataTableEntity @JobsTable -Entity $Export.Row -Force -ErrorAction SilentlyContinue
        }
    }
}
