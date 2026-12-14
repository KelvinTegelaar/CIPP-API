function Start-TenantDynamicGroupOrchestrator {
    <#
    .SYNOPSIS
    Start the Tenant Dynamic Group Orchestrator

    .FUNCTIONALITY
    Entrypoint
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        # Group IDs to evaluate. Empty or 'All' evaluates every dynamic group
        [string[]]$GroupId,
        # customerId of the only tenant to evaluate
        [string]$TenantFilter
    )

    try {
        Write-Information 'Updating Dynamic Tenant Groups'
        $AllGroups = -not $GroupId -or $GroupId -contains 'All'
        # Named groups are passed on as given: the evaluator reads them fresh, while this lookup
        # is cached per worker and scoped to the caller, so it can miss a group that exists.
        $GroupCount = if ($AllGroups) { @(Get-TenantGroups -Dynamic:$true).Count } else { $GroupId.Count }

        if ($GroupCount -gt 0) {
            Write-Information "Found $GroupCount dynamic tenant groups"
            $Queue = New-CippQueueEntry -Name 'Dynamic Tenant Groups' -TotalTasks 1
            # One task for all groups, so tenants and licences are loaded once rather than per group
            $TenantBatch = [PSCustomObject]@{
                Name         = if ($AllGroups) { 'All dynamic groups' } else { "$GroupCount dynamic group(s)" }
                Id           = if (-not $AllGroups) { $GroupId }
                TenantId     = $TenantFilter
                FunctionName = 'UpdateDynamicTenantGroup'
                QueueId      = $Queue.RowKey
            }
            $InputObject = [PSCustomObject]@{
                OrchestratorName = 'UpdateDynamicTenantGroups'
                AllowCollision   = -not $AllGroups
                Batch            = @($TenantBatch)
                SkipLog          = $true
            }
            if ($PSCmdlet.ShouldProcess('Start-TenantDynamicGroupOrchestrator', 'Starting Tenant Dynamic Group Orchestrator')) {
                Start-CIPPOrchestrator -InputObject $InputObject
            }
        } else {
            Write-Information 'No tenants require permissions update'
        }
    } catch {
        Write-LogMessage -API 'TenantGroups' -message "Failed to start the dynamic tenant group update: $($_.Exception.Message)" -sev Error -LogData (Get-CippException -Exception $_)
        throw
    }
}
