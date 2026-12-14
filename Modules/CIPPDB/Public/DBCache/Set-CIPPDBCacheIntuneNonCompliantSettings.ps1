function Set-CIPPDBCacheIntuneNonCompliantSettings {
    <#
    .SYNOPSIS
        Caches every failing compliance setting on every non-compliant device from the
        NoncompliantDevicesAndSettingsV3 export submitted earlier.

    .DESCRIPTION
        One row per device per failing setting, the same data as Intune's Noncompliant devices and
        settings report. The synchronous getNoncompliantDevicesAndSettingsReport action answers 403
        for CIPP (delegated and app-only), so the export is the only way in. Read by
        Invoke-ListDeviceNonCompliance for the Non-Compliant Devices page.

    .PARAMETER TenantFilter
        The tenant to cache non-compliant settings for.

    .PARAMETER QueueId
        Optional queue ID for progress tracking.

    .PARAMETER WaitForExport
        Keep polling until Intune has finished the export instead of leaving it for the next run.
        Set for an on-demand sync, where nothing else comes back to read the export for hours.
        Also refreshes the ManagedDevices cache while the export is prepared, and throws when the
        export is not cached, so the sync's queue does not report a success that changed nothing.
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
        $Export = Get-CIPPIntuneReportExportJob -TenantFilter $TenantFilter -ReportName 'NoncompliantDevicesAndSettingsV3'
        if ($WaitForExport) {
            # The report shows each device's compliance state from this cache. Refreshing it here,
            # not as a second sync, means the one queue the page follows ends with both up to date
            Set-CIPPDBCacheManagedDevices -TenantFilter $TenantFilter
            $Deadline = [datetime]::UtcNow.AddSeconds($WaitSeconds)
            while (-not $Export -and [datetime]::UtcNow -lt $Deadline) {
                Start-Sleep -Seconds $PollSeconds
                $Export = Get-CIPPIntuneReportExportJob -TenantFilter $TenantFilter -ReportName 'NoncompliantDevicesAndSettingsV3'
            }
            if (-not $Export) { throw "Intune had not finished the export after $WaitSeconds seconds. Sync again in a few minutes to read it." }
        }
        if (-not $Export) { return }

        $Settings = Get-CIPPIntuneReportExportRows -Url $Export.Url | ForEach-Object {
            $Row = $_
            if (-not $Row.DeviceId) { return }
            [pscustomobject]@{
                id                = "$($Row.DeviceId)-$($Row.PolicyName)-$($Row.SettingName)"
                deviceId          = $Row.DeviceId
                deviceName        = $Row.DeviceName
                userPrincipalName = $Row.UPN
                os                = $Row.OS
                osVersion         = $Row.OSVersion
                policyName        = $Row.PolicyName
                settingName       = $Row.SettingNm ?? $Row.SettingName
                settingStatus     = $Row.SettingStatus
                errorCode         = $Row.ErrorCode
            }
        }
        $Settings = @($Settings)

        # No rows is the healthy state, so an empty export must clear the previous run's failures
        Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntuneNonCompliantSettings' -Data $Settings -AddCount -ClearOnEmpty
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Cached $($Settings.Count) non-compliant setting rows from export $($Export.JobId)" -sev Info
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Failed to cache non-compliant settings: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        if ($WaitForExport) { throw }
    } finally {
        if ($Export) {
            $JobsTable = Get-CIPPTable -tablename 'IntuneReportJobs'
            Remove-CIPPAzDataTableEntity @JobsTable -Entity $Export.Row -Force -ErrorAction SilentlyContinue
        }
    }
}
