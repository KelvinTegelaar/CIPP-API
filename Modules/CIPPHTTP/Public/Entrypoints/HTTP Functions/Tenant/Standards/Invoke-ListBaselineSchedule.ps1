function Invoke-ListBaselineSchedule {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.Baselines.Read
    .SYNOPSIS
        Baseline run schedule
    .DESCRIPTION
        Returns when the scheduled baseline run next starts and when it last started, as UTC times.
        Both are null when the schedule is not known.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    try {
        # RowKey is the Start-CIPPBaselineOrchestrator Id in Config/CIPPTimers.json
        $Table = Get-CIPPTable -TableName 'CIPPTimers'
        $Timer = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'Timer' and RowKey eq '9f2c7b1e-4a6d-4c3f-8b9a-5e1d2f7c0a44'" -Property PartitionKey, RowKey, NextFire, LastFired -ErrorAction Stop
        $Body = @{
            NextRun = $Timer.NextFire
            LastRun = $Timer.LastFired
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Body = @{ Results = "Failed to read the baseline schedule: $($_.Exception.Message)" }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
