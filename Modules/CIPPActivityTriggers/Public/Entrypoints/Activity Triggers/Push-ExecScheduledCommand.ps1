function Push-ExecScheduledCommand {
    <#
    .FUNCTIONALITY
        Entrypoint
    #>
    param($Item)

    function Write-CippResultLog {
        param([string]$Prefix, $Value, [int]$MaxItems = 25, [int]$MaxChars = 4096)
        $Items = @($Value)
        $ToLog = $Value
        $Suffix = ''
        if ($Items.Count -gt $MaxItems) {
            $ToLog = $Items[0..($MaxItems - 1)]
            $Suffix = " ...[$($Items.Count) items total, first $MaxItems logged]"
        }
        try { $Json = $ToLog | ConvertTo-Json -Depth 10 -Compress } catch { $Json = "$ToLog" }
        if (-not $Json) { $Json = '' }
        if ($Json.Length -gt $MaxChars) { $Json = $Json.Substring(0, $MaxChars) + '...[truncated]' }
        Write-Information "${Prefix}: $Json$Suffix"
    }

    $item = $Item | ConvertTo-Json -Depth 100 | ConvertFrom-Json
    Write-Information "We are going to be running a scheduled task: $($Item.TaskInfo.Name) ($($Item.TaskInfo.RowKey)), command $($Item.Command), tenant $($Item.TaskInfo.Tenant), recurrence $($Item.TaskInfo.Recurrence), state $($Item.TaskInfo.TaskState)"

    # Define orchestrator-based commands that handle their own post-execution and state updates
    $OrchestratorBasedCommands = @('Invoke-CIPPOffboardingJob')

    # Initialize AsyncLocal storage for thread-safe per-invocation context
    # Store task id in CIPPCore module-scoped AsyncLocal storage so Write-LogMessage can read it -
    # global vars are unreliable in Azure Functions
    $AlertRun = @{}
    $TaskContext = @{ TaskId = $Item.TaskInfo.RowKey; AlertReNotify = [string]$Item.TaskInfo.AlertReNotify -eq 'True'; AlertRun = $AlertRun; PrivilegedUserRestricted = [string]$Item.TaskInfo.PrivilegedUserRestricted -eq 'True' }
    Set-CippScheduledTaskContext @TaskContext

    # Store action source + creating user identity (from stored headers) for outbound User-Agent attribution
    $Headers = $Item.Parameters.Headers
    Set-CippUserAgentContext -Headers $Headers -Source 'scheduled-task' -TaskId $Item.TaskInfo.RowKey

    $Table = Get-CippTable -tablename 'ScheduledTasks'
    $task = $Item.TaskInfo
    # Set by Add-CIPPScheduledTask when the creator lacked Identity.PrivilegedUser.ReadWrite.
    $PrivilegedUserRestricted = [string]$task.PrivilegedUserRestricted -eq 'True'
    $commandParameters = $Item.Parameters | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
    # A task's own record never comes from its stored parameters.
    foreach ($Key in @($commandParameters.Keys)) { if ($Key -eq 'TaskInfo') { $commandParameters.Remove($Key) } }

    # Handle tenant resolution - support both direct tenant and group-expanded tenants
    $Tenant = $Item.Parameters.TenantFilter ?? $Item.TaskInfo.Tenant

    # Detect if this is a multi-tenant task that should store results per-tenant
    $IsMultiTenantTask = ($task.Tenant -eq 'AllTenants' -or $task.TenantGroup)
    if (!$IsMultiTenantTask) { $Tenant = $task.Tenant }

    # Detect if this is an individual tenant execution within a multi-tenant task
    # In this case, skip parent task state updates - the PostExecution function will handle it
    $IsMultiTenantExecution = $IsMultiTenantTask -and ($Tenant -ne $task.Tenant)

    # For tenant group tasks, the tenant will be the expanded tenant from the orchestrator
    # We don't need to expand groups here as that's handled in the orchestrator
    $TenantInfo = Get-Tenants -TenantFilter $Tenant
    # While the command of a task for one customer tenant runs, its Graph and Exchange requests stay on that tenant.
    # An excluded tenant is left out of the lookup above and still counts as the task's tenant here.
    $TaskTenantRow = if ($TenantInfo.customerId -or $task.Tenant -eq 'AllTenants') { $TenantInfo } else { Get-Tenants -IncludeAll -TenantFilter $Tenant }
    $TaskTenant = if ($task.Tenant -ne 'AllTenants' -and $TaskTenantRow.customerId -and $TaskTenantRow.customerId -ne $env:TenantID -and $TaskTenantRow.isPartnerTenantRow -ne $true) { $TaskTenantRow.customerId }

    $CurrentTask = Get-AzDataTableEntity @Table -Filter "PartitionKey eq '$($task.PartitionKey)' and RowKey eq '$($task.RowKey)'"
    if (!$CurrentTask) {
        Write-Information "The task $($task.Name) for tenant $($task.Tenant) does not exist in the ScheduledTasks table. Exiting."
        Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
        return
    }
    if ($CurrentTask.TaskState -eq 'Completed' -and !$IsMultiTenantTask) {
        Write-Information "The task $($task.Name) for tenant $($task.Tenant) is already completed. Skipping execution."
        Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
        return
    }
    # Task should be 'Pending' (queued by orchestrator) or 'Running' (retry/recovery)
    # We accept both to handle edge cases

    # NOTE: Recurring scheduled tasks intentionally have NO rerun-cache protection here.
    # Duplicate execution is already prevented by the orchestrator's own state machine:
    #   - the ETag claim flips the task to 'Pending' atomically (no concurrent dispatch),
    #   - 'Pending'/'Running' tasks are not re-picked until they go stale (1h/4h),
    #   - ScheduledTime is advanced on completion so the task isn't eligible again until due.
    # A separate rerun cache (Test-CIPPRerun) was a second, independent clock that drifted out
    # of sync with ScheduledTime whenever a run didn't finish advancing the schedule, which both
    # deadlocked tasks and blocked the orchestrator's stuck-task recovery. ScheduledTime is the
    # single source of truth.

    # Each claim stamps ExecutedTime on its dispatch; a newer value on the row means this dispatch was superseded (e.g. a stale Pending reclaim)
    if (!$IsMultiTenantExecution -and $task.ExecutedTime -and [string]$CurrentTask.ExecutedTime -ne [string]$task.ExecutedTime) {
        Write-Information "Task $($task.Name) for tenant $Tenant was claimed again after this dispatch. Skipping to prevent duplicate execution."
        Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
        return
    }

    if ($task.Trigger) {
        # Extract trigger data from the task and process
        $Trigger = if (Test-Json -Json $task.Trigger) { $task.Trigger | ConvertFrom-Json } else { $task.Trigger }
        $TriggerType = $Trigger.Type.value ?? $Trigger.Type
        if ($TriggerType -eq 'DeltaQuery') {
            $IsTriggerTask = $true

            #if recurrence is just a number, add it in days.
            if ($task.Recurrence -match '^\d+$') {
                $task.Recurrence = $task.Recurrence + 'd'
            }
            $secondsToAdd = switch -Regex ($task.Recurrence) {
                '(\d+)m$' { [int64]$matches[1] * 60 }
                '(\d+)h$' { [int64]$matches[1] * 3600 }
                '(\d+)d$' { [int64]$matches[1] * 86400 }
                default { 0 }
            }

            $Minutes = [int]($secondsToAdd / 60)

            # Without this a throw here escapes the entrypoint, leaving the task on the orchestrator's
            # 'Pending' claim with nothing recorded, to be re-picked as a stale claim every hour.
            try {
                $DeltaUrl = Get-DeltaQueryUrl -TenantFilter $Tenant -PartitionKey $task.RowKey
                $DeltaQuery = @{
                    DeltaUrl     = $DeltaUrl
                    TenantFilter = $Tenant
                    PartitionKey = $task.RowKey
                }
                $Query = New-GraphDeltaQuery @DeltaQuery

                $DeltaQueryConditions = @{
                    Query        = $Query
                    Trigger      = $Trigger
                    TenantFilter = $Tenant
                    LastTrigger  = [datetime]::UtcNow.AddMinutes(-$Minutes)
                }
                $DeltaResults = Test-DeltaQueryConditions @DeltaQueryConditions
            } catch {
                $ExceptionData = Get-CippException -Exception $_
                if (!$IsMultiTenantExecution) {
                    $NextRun = Get-CIPPScheduledTaskNextRun -Recurrence $task.Recurrence -ScheduledTime $task.ScheduledTime
                    $null = Update-AzDataTableEntity -Force @Table -Entity @{
                        PartitionKey  = $task.PartitionKey
                        RowKey        = $task.RowKey
                        Results       = "$($ExceptionData.NormalizedError)"
                        ScheduledTime = $NextRun -gt 0 ? [string]$NextRun : [string]$task.ScheduledTime
                        TaskState     = $secondsToAdd -gt 0 ? 'Failed - Planned' : 'Failed'
                    }
                }
                Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Failed to evaluate the delta query trigger for task $($task.Name): $($ExceptionData.NormalizedError)" -sev Error -LogData $ExceptionData
                Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
                return
            }

            if (-not $DeltaResults.ConditionsMet) {
                Write-Information "Delta query conditions not met for tenant $Tenant. Skipping execution."
                # update interval
                $nextRunUnixTime = Get-CIPPScheduledTaskNextRun -Recurrence $task.Recurrence -ScheduledTime $task.ScheduledTime
                $null = Update-AzDataTableEntity -Force @Table -Entity @{
                    PartitionKey  = $task.PartitionKey
                    RowKey        = $task.RowKey
                    TaskState     = 'Planned'
                    ScheduledTime = [string]$nextRunUnixTime
                }
                Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
                return
            }
        }
    } else {
        $IsTriggerTask = $false
    }

    # An alert's catalog entry can set a minimumRunInterval. A task still saved with a shorter recurrence keeps its
    # schedule, but a run whose slot is sooner than the minimum after this tenant's last completed slot is skipped.
    # Slots (ScheduledTime) sit on the recurrence grid, so a run picked up late does not push later runs back.
    $IsAlert = $Item.Command -like 'Get-CIPPAlert*'
    $MinimumInterval = $null
    $RunStart = [datetime]::UtcNow
    $RunSlot = $task.ScheduledTime -as [int64]
    if ($RunSlot -le 0) { $RunSlot = [datetimeoffset]::new($RunStart).ToUnixTimeSeconds() }
    if ($IsAlert) {
        try {
            $AlertName = $Item.Command -replace '^Get-CIPPAlert', ''
            $Catalog = Get-Content -Path (Join-Path $env:CIPPRootPath 'Config\alerts.json') -Raw | ConvertFrom-Json
            $MinimumInterval = $Catalog.Where({ $_.name -eq $AlertName }, 'First')[0].minimumRunInterval
        } catch {
            Write-Information "Could not read the alert catalog: $($_.Exception.Message)"
        }
    }
    if ($MinimumInterval) {
        $RecurrenceSeconds, $MinimumSeconds = foreach ($Value in [string]$task.Recurrence, [string]$MinimumInterval) {
            if ($Value -match '^\d+$') { $Value = '{0}d' -f $Value }
            switch -Regex ($Value) {
                '(\d+)m$' { [int64]$Matches[1] * 60 }
                '(\d+)h$' { [int64]$Matches[1] * 3600 }
                '(\d+)d$' { [int64]$Matches[1] * 86400 }
                default { [int64]0 }
            }
        }
        if ($RecurrenceSeconds -lt $MinimumSeconds) {
            $TenantKey = if ($TenantInfo.customerId) { $TenantInfo.customerId } else { $Tenant }
            $HistoryTable = Get-CippTable -tablename 'AlertRunHistory'
            $SafeRowKey = ConvertTo-CIPPODataFilterValue -Value ('{0}_{1}' -f $task.RowKey, $TenantKey) -Type String
            $LastRun = Get-CIPPAzDataTableEntity @HistoryTable -Filter "PartitionKey eq 'LastRun' and RowKey eq '$SafeRowKey'"
            $LastSlot = [int64]($LastRun.ScheduledTime -as [int64])
            if ($LastSlot -gt 0 -and ($RunSlot - $LastSlot) -lt $MinimumSeconds) {
                $Summary = 'Skipped: this alert runs at most every {0}, and it last completed for this tenant for the run scheduled at {1:yyyy-MM-dd HH:mm} UTC.' -f $MinimumInterval, [datetimeoffset]::FromUnixTimeSeconds($LastSlot).UtcDateTime
                Write-Information $Summary
                Add-CIPPAlertRunHistory -Task $task -Tenant $Tenant -TenantId $TenantInfo.customerId -Outcome 'Skipped' -Summary $Summary -StartedUtc $RunStart -ScheduledTime $RunSlot
                if (!$IsMultiTenantExecution) {
                    $nextRunUnixTime = Get-CIPPScheduledTaskNextRun -Recurrence $task.Recurrence -ScheduledTime $task.ScheduledTime
                    if ($nextRunUnixTime -eq 0) { $nextRunUnixTime = $task.ScheduledTime }
                    $null = Update-AzDataTableEntity -Force @Table -Entity @{
                        PartitionKey  = $task.PartitionKey
                        RowKey        = $task.RowKey
                        TaskState     = 'Planned'
                        ScheduledTime = "$nextRunUnixTime"
                    }
                }
                Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
                # Push-ScheduledTaskPostExecution counts an empty result as a failed tenant.
                return 'Task Skipped: ran within its minimum interval.'
            }
        }
    }

    # Only update parent task state if this is NOT a multi-tenant execution
    # Multi-tenant executions have their parent state managed by PostExecution
    if (!$IsMultiTenantExecution) {
        $null = Update-AzDataTableEntity -Force @Table -Entity @{
            PartitionKey = $task.PartitionKey
            RowKey       = $task.RowKey
            TaskState    = 'Running'
        }
    }

    $Command = $ExecutionContext.InvokeCommand.GetCommand($Item.Command, 'Function')
    if ($null -eq $Command) {
        $Results = "Task Failed: The command $($Item.Command) does not exist."
        $State = 'Failed'
        if (!$IsMultiTenantExecution) {
            Update-AzDataTableEntity -Force @Table -Entity @{
                PartitionKey = $task.PartitionKey
                RowKey       = $task.RowKey
                Results      = "$Results"
                TaskState    = $State
            }
        }

        Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Failed to execute task $($task.Name): The command $($Item.Command) does not exist." -sev Error
        Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
        return
    }

    if ($Command.ModuleName -notin @('CIPPCore', 'CIPPAlerts', 'CIPPStandards', 'CIPPBaselines', 'CIPPTests', 'CIPPDB', 'CippExtensions', 'CIPPActivityTriggers')) {
        $State = 'Failed'
        Write-LogMessage -headers $Headers -API 'ScheduledTask' -message "Blocked attempt to schedule command from unauthorized module: $($Command.ModuleName)\$($Item.Command)" -Sev 'Warning'
        $Results = "Task blocked: The command '$($Item.Command)' is not permitted to run as a scheduled task."
        if (!$IsMultiTenantExecution) {
            Update-AzDataTableEntity -Force @Table -Entity @{
                PartitionKey = $task.PartitionKey
                RowKey       = $task.RowKey
                Results      = "$Results"
                TaskState    = $State
            }
        }
        Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
        return
    }
    if ($Command.Name -in (Get-CIPPSchedulerBlockedCommands)) {
        $Results = "Task blocked: '$($Item.Command)' is not permitted to run as a scheduled task."
        $State = 'Failed'
        Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Blocked execution of restricted command '$($Item.Command)' in task $($task.Name)" -sev Warning
        if (!$IsMultiTenantExecution) {
            Update-AzDataTableEntity -Force @Table -Entity @{
                PartitionKey = $task.PartitionKey
                RowKey       = $task.RowKey
                Results      = "$Results"
                TaskState    = $State
            }
        }
        Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
        return
    }

    $Function = $Command

    try {
        $PossibleParams = $Function.Parameters.Keys
        $keysToRemove = [System.Collections.Generic.List[string]]@()
        foreach ($key in $commandParameters.Keys) {
            if (-not ($PossibleParams -contains $key)) {
                $keysToRemove.Add($key)
            }
        }
        foreach ($key in $keysToRemove) {
            $commandParameters.Remove($key)
        }
    } catch {
        Write-Information "Failed to remove parameters: $($_.Exception.Message)"
    }

    # Stored parameters are user input: the command's tenant parameter is forced to the authorized
    # task tenant so a stored value can never target another tenant. When a command declares more
    # than one tenant-identifying name, only the most specific one is injected and the others are
    # dropped so the command resolves them itself.
    $DeclaredTenantParams = [array](@('TenantFilter', 'Tenant', 'TenantId') | Where-Object { $Function.Parameters.ContainsKey($_) })
    foreach ($TenantParamName in $DeclaredTenantParams) {
        $StoredTenantValue = $commandParameters[$TenantParamName]
        $StoredTenantString = [string]($StoredTenantValue.value ?? $StoredTenantValue)
        if (![string]::IsNullOrWhiteSpace($StoredTenantString) -and $StoredTenantString -ne [string]$Tenant) {
            Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Task $($task.Name): stored parameter -$TenantParamName value '$StoredTenantString' does not match the authorized tenant '$Tenant' and was overridden." -sev Error
        }
        if ($TenantParamName -eq $DeclaredTenantParams[0]) {
            $commandParameters[$TenantParamName] = $Tenant
        } else {
            $commandParameters.Remove($TenantParamName)
        }
    }

    # The same rule applies to every other tenant value in the stored parameters, at the top level (-customerId)
    # and inside an object parameter (-Item): each is forced to the task tenant as well. An all-tenants task is
    # left alone - its creator already had every tenant.
    if ($Tenant -and $Tenant -ne 'AllTenants') {
        $OwnTenantValues = @(foreach ($Value in $Tenant, $TenantInfo.customerId, $TenantInfo.defaultDomainName, $TenantInfo.initialDomainName) { if ($Value) { $Value } })
        $ForeignTenants = [System.Collections.Generic.List[string]]::new()
        $Pending = [System.Collections.Generic.Stack[object]]::new()
        $Pending.Push($commandParameters)
        $CommandText = $null
        while ($Pending.Count -gt 0) {
            $Node = $Pending.Pop()
            if ($Node -is [System.Collections.IDictionary]) {
                foreach ($Key in @($Node.Keys)) {
                    $Child = $Node[$Key]
                    if ($Key -notin 'TenantFilter', 'Tenant', 'TenantId', 'customerId', 'defaultDomainName', 'TenantGUID') {
                        if ($null -ne $Child -and $Child -isnot [string]) { $Pending.Push($Child) }
                        continue
                    }
                    # Below the top level a key is read by its exact spelling, so it is passed as the command spells it.
                    if ($Node -ne $commandParameters) {
                        $CommandText ??= $Function.Definition
                        if ($CommandText -cnotmatch "\.$Key\b" -and $CommandText -match "\.($Key)\b" -and -not $Node.Contains($Matches[1])) {
                            $Node[$Matches[1]] = $Child
                            $Node.Remove($Key)
                            $Key = $Matches[1]
                        }
                    }
                    # A tenant picked in the UI is stored as a selector object; its value is what a command reads.
                    $Holder, $Names = $Node, @($Key)
                    if ($Child -is [System.Collections.IDictionary]) {
                        $Pending.Push($Child)
                        $Holder, $Names = $Child, @(foreach ($Name in @($Child.Keys)) { if ($Name -eq 'value') { $Name } })
                    } elseif ($Child -is [System.Collections.IList]) {
                        $Pending.Push($Child)
                    }
                    # A task has one tenant, so a value that names any other tenant is replaced whole.
                    foreach ($Name in $Names) {
                        $Stored = [System.Collections.Generic.List[string]]::new()
                        $Entries = [System.Collections.Generic.Stack[object]]::new()
                        $Entries.Push($Holder[$Name])
                        while ($Entries.Count -gt 0) {
                            $Entry = $Entries.Pop()
                            if ($Entry -is [System.Collections.IDictionary]) {
                                $Values = @(foreach ($Inner in @($Entry.Keys)) { if ($Inner -eq 'value') { , $Entry[$Inner] } })
                                if ($Values.Count -gt 0) { $Entry = $Values }
                            }
                            if ($Entry -is [System.Collections.IList]) {
                                foreach ($Inner in $Entry) { $Entries.Push($Inner) }
                                continue
                            }
                            $Text = [string]$Entry
                            if (-not [string]::IsNullOrWhiteSpace($Text) -and $Text -notin $OwnTenantValues) { $Stored.Add($Text) }
                        }
                        if ($Stored.Count -eq 0) { continue }
                        $ForeignTenants.AddRange($Stored)
                        $Holder[$Name] = if ($Key -in 'TenantId', 'customerId', 'TenantGUID' -and $TenantInfo.customerId) { $TenantInfo.customerId } else { $Tenant }
                    }
                }
            } elseif ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string]) {
                foreach ($Entry in $Node) { if ($null -ne $Entry -and $Entry -isnot [string]) { $Pending.Push($Entry) } }
            }
        }
        if ($ForeignTenants.Count -gt 0) {
            Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Task $($task.Name): stored parameters named other tenants ($(($ForeignTenants | Sort-Object -Unique) -join ', ')), which do not match the authorized tenant '$Tenant'; the authorized tenant was used." -sev Error
        }
    }

    if ($IsTriggerTask -eq $true -and $Trigger.ExecutePerResource -ne $true) {
        # iterate through paramters looking for %variables% and replace them with matched data from the delta query
        # examples would be %id% to be the id of the result
        # if %triggerdata% is found, pass the entire matched data object
        try {
            foreach ($key in @($commandParameters.Keys)) {
                if ($commandParameters[$key] -is [string]) {
                    if ($commandParameters[$key] -match '^%(.*)%$') {
                        $variableName = $matches[1]
                        if ($variableName -eq 'triggerdata') {
                            Write-Information "Replacing parameter $key with full matched data object."
                            $commandParameters[$key] = $DeltaResults.MatchedData
                        } else {
                            # Replace with array of matched property values
                            Write-Information "Replacing parameter $key with matched data property '$variableName'."
                            $commandParameters[$key] = $DeltaResults.MatchedData | Select-Object -ExpandProperty $variableName
                        }
                    }
                }
            }
        } catch {
            Write-Information "Failed to process trigger data parameters: $($_.Exception.Message)"
        }
    } elseif ($IsTriggerTask -eq $true -and $Trigger.ExecutePerResource -eq $true) {
        Write-Information 'This is a trigger task with ExecutePerResource set to true. Iterating through matched data to execute command per resource.'
        $ResourceRuns = 0
        $ResourceFailures = 0
        $results = foreach ($dataItem in $DeltaResults.MatchedData) {
            $ResourceRuns++
            $individualCommandParameters = $commandParameters.Clone()
            try {
                foreach ($key in @($individualCommandParameters.Keys)) {
                    if ($individualCommandParameters[$key] -is [string]) {
                        if ($individualCommandParameters[$key] -match '^%(.*)%$') {
                            if ($matches[1] -eq 'triggerdata') {
                                Write-Information "Replacing parameter $key with full matched data object for individual execution."
                                $individualCommandParameters[$key] = $dataItem
                            } else {
                                $variableName = $matches[1]
                                Write-Information "Replacing parameter $key with matched data property '$variableName' for individual execution."
                                $individualCommandParameters[$key] = $dataItem.$variableName
                            }
                        }
                    }
                }
            } catch {
                Write-Information "Failed to process trigger data parameters for individual execution: $($_.Exception.Message)"
            }
            try {
                $LoggedParameters = $individualCommandParameters.Clone()
                $LoggedParameters.Remove('Headers')
                Write-CippResultLog -Prefix "Executing command $($Item.Command) for individual matched data item with parameters" -Value $LoggedParameters
                if ($PrivilegedUserRestricted) {
                    $Targets = @(Get-CIPPPrivilegedUserTaskTarget -Command $Command.Name -Parameters $individualCommandParameters -TenantFilter $Tenant)
                    if ($Targets.Count -gt 0) { Assert-CippPrivilegedUserAccess -TenantFilter $Tenant -UserId $Targets -Enforce }
                }
                try {
                    Set-CippScheduledTaskContext @TaskContext -TaskTenant $TaskTenant
                    & $Item.Command @individualCommandParameters
                } finally { Set-CippScheduledTaskContext @TaskContext }
                Write-CippResultLog -Prefix 'Results for individual execution' -Value $results
            } catch {
                # Emitted into the results so the failure shows on the task and in its notifications instead of only in the function log.
                $ResourceFailures++
                Write-Information "Failed to execute command for individual matched data item: $($_.Exception.Message)"
                "Task Failed: $($_.Exception.Message)"
            }
        }
        # Same rule as the multi-tenant aggregation: the run is failed when every resource failed. Partial failures stay visible in the results.
        if ($ResourceRuns -gt 0 -and $ResourceFailures -eq $ResourceRuns) {
            $State = 'Failed'
            Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Failed to execute task $($task.Name): the command failed for all $ResourceRuns matched resource(s). See the task results for details." -sev Error
        }
    }

    try {
        if (-not $Trigger.ExecutePerResource) {
            try {
                # For orchestrator-based commands, add TaskInfo to enable post-execution updates
                if ($Item.Command -in 'Invoke-CIPPOffboardingJob', 'Invoke-CIPPOnboardingJob') {
                    Write-Information 'Adding TaskInfo to command parameters for the offboarding or onboarding job'
                    $commandParameters['TaskInfo'] = $task
                }

                $LoggedParameters = $commandParameters.Clone()
                $LoggedParameters.Remove('Headers')
                $LoggedParameters.Remove('TaskInfo')
                Write-CippResultLog -Prefix "Starting task: $($Item.Command) for tenant: $Tenant with parameters" -Value $LoggedParameters
                if ($PrivilegedUserRestricted) {
                    $Targets = @(Get-CIPPPrivilegedUserTaskTarget -Command $Command.Name -Parameters $commandParameters -TenantFilter $Tenant)
                    if ($Targets.Count -gt 0) { Assert-CippPrivilegedUserAccess -TenantFilter $Tenant -UserId $Targets -Enforce }
                }
                try {
                    Set-CippScheduledTaskContext @TaskContext -TaskTenant $TaskTenant
                    $results = & $Item.Command @commandParameters
                } finally { Set-CippScheduledTaskContext @TaskContext }
            } catch {
                $ExceptionData = Get-CippException -Exception $_
                $results = "Task Failed: $($ExceptionData.NormalizedError)"
                $State = 'Failed'
                Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Failed to execute task $($task.Name): $($ExceptionData.NormalizedError)" -sev Error -LogData $ExceptionData
            }
            Write-Information 'Ran the command. Processing results'
            # A recurring command can end its own recurrence by setting Recurrence to '0' on its row
            # (Invoke-CIPPIntuneApprovalRetry does, once its approval request is resolved).
            if ($task.Recurrence -and $task.Recurrence -ne '0') {
                $LatestRecurrence = (Get-AzDataTableEntity @Table -Filter "PartitionKey eq '$($task.PartitionKey)' and RowKey eq '$($task.RowKey)'" -Property Recurrence).Recurrence
                if ($null -ne $LatestRecurrence) { $task.Recurrence = $LatestRecurrence }
            }
        }

        # Extract TaskAttachments from structured output before general result processing
        $TaskAttachments = $null
        if ($results -is [hashtable] -and $results.ContainsKey('TaskAttachments')) {
            $TaskAttachments = $results.TaskAttachments
            $results = $results.Results
        } elseif ($results -is [PSCustomObject] -and $null -ne $results.TaskAttachments) {
            $TaskAttachments = $results.TaskAttachments
            $results = $results.Results
        }

        Write-CippResultLog -Prefix 'Results' -Value $results
        if ($item.command -like 'Get-CIPPAlert*') {
            Write-Information 'This is an alert task. Processing results as alerts.'
            $Outcome = if ($State -eq 'Failed') { 'Failed' } elseif ($AlertRun.Reported) { 'Completed' } else { 'Not reported' }
            $Summary = switch ($Outcome) {
                'Failed' { [string]$results }
                'Completed' { '{0} new, {1} reopened, {2} continuing, {3} resolved, {4} snoozed' -f [int]$AlertRun.New, [int]$AlertRun.Reopened, [int]$AlertRun.Continuing, [int]$AlertRun.Resolved, [int]$AlertRun.Snoozed }
                default { 'The alert finished without reporting a result, so the check may not have completed. See the logbook for this tenant.' }
            }
            Add-CIPPAlertRunHistory -Task $task -Tenant $Tenant -TenantId $TenantInfo.customerId -Outcome $Outcome -Summary $Summary -Counts $AlertRun -StartedUtc $RunStart -ScheduledTime $RunSlot -DurationMs ([int64]([datetime]::UtcNow - $RunStart).TotalMilliseconds) -RecordCompletion:($Outcome -eq 'Completed' -and [bool]$MinimumInterval)
            if ($Outcome -eq 'Completed' -and [int]$AlertRun.Open -eq 0 -and $task.PostExecution -like '*psa*') {
                Close-CippExtAlertTicket -TenantFilter $Tenant -ConsolidationKey "$Tenant|$($task.RowKey)" -AlertName $task.Name -ResolvedCount ([int]$AlertRun.Resolved)
            }
            $results = @($results)
            $TaskType = 'Alert'
        } else {
            Write-Information 'This is a scheduled task. Processing results as scheduled task.'
            $TaskType = 'Scheduled Task'

            if (!$results) {
                $results = 'Task completed successfully'
            }

            if ($results -is [String]) {
                $results = @{ Results = $results }
            } elseif ($results -is [array] -and $results[0] -is [string] -or $results[0].resultText -is [string]) {
                $results = $results | Where-Object { $_ -is [string] -or $_.resultText -is [string] }
                $results = $results | ForEach-Object {
                    $Message = $_.resultText ?? $_
                    @{ Results = $Message }
                }
            }
            Write-CippResultLog -Prefix 'Results after processing' -Value $results
            Write-Information 'Moving onto storing results'
            if ($results -is [string]) {
                $StoredResults = $results
            } else {
                $results = $results | Select-Object * -ExcludeProperty RowKey, PartitionKey
                $StoredResults = $results | ConvertTo-Json -Compress -Depth 20 | Out-String
            }
        }
        Write-CippResultLog -Prefix 'Results' -Value $results
        if ($StoredResults.Length -gt 64000 -or $IsMultiTenantTask) {
            $TaskResultsTable = Get-CippTable -tablename 'ScheduledTaskResults'
            $TaskResults = @{
                PartitionKey = $task.RowKey
                RowKey       = $Tenant
                Results      = [string](ConvertTo-Json -Compress -Depth 20 $results)
            }
            $null = Add-CIPPAzDataTableEntity @TaskResultsTable -Entity $TaskResults -Force
            $StoredResults = @{ Results = 'Completed, details are available in the More Info pane' } | ConvertTo-Json -Compress
        }
    } catch {
        Write-Information "Failed to run task: $($_.Exception.Message)"
        # Captured before anything else can overwrite $_. Get-NormalizedError unwraps a JSON Graph or
        # Exchange error body and returns the original string when it recognises nothing, so this is
        # never less informative than the raw exception message it replaced.
        $ExceptionData = Get-CippException -Exception $_
        $errorMessage = $ExceptionData.NormalizedError
        $nextRunUnixTime = Get-CIPPScheduledTaskNextRun -Recurrence $task.Recurrence -ScheduledTime $task.ScheduledTime
        if ($nextRunUnixTime -eq 0) { $nextRunUnixTime = $task.ScheduledTime }
        # Failed is terminal. An empty recurrence or a trigger that fires once must not be re-queued, same as the final state write below.
        $IsRecurring = $task.Recurrence -and $task.Recurrence -ne '0' -and ($Trigger.ExecutionMode.value ?? $Trigger.ExecutionMode) -ne 'once'
        $State = $IsRecurring ? 'Failed - Planned' : 'Failed'
        # The final state write stores $StoredResults; carry the error there so partial or empty results do not replace it.
        $StoredResults = "$errorMessage"
        Write-Information "The job failed. It was scheduled for $($task.ScheduledTime). The next runtime should be $nextRunUnixTime"
        if (!$IsMultiTenantExecution) {
            Update-AzDataTableEntity -Force @Table -Entity @{
                PartitionKey  = $task.PartitionKey
                RowKey        = $task.RowKey
                Results       = "$errorMessage"
                ScheduledTime = "$nextRunUnixTime"
                TaskState     = $State
            }
        }
        Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Failed to execute task $($task.Name): $errorMessage" -sev Error -LogData $ExceptionData
    }

    # For orchestrator-based commands, skip post-execution alerts as they will be handled by the orchestrator's post-execution function
    if ($Results -and $Item.Command -notin $OrchestratorBasedCommands -and -not [string]::IsNullOrWhiteSpace($Task.PostExecution)) {
        Write-Information "Sending task results to post execution target(s): $($Task.PostExecution -join ', ')."
        $AlertParams = @{
            Results      = $Results
            TaskInfo     = $task
            TenantFilter = $Tenant
            TaskType     = $TaskType
        }
        if ($TaskAttachments) {
            $AlertParams.Attachments = $TaskAttachments
        }
        $PostExecutionResults = @(Send-CIPPScheduledTaskAlert @AlertParams)
        # Keep the delivery outcomes with the task, so a failed webhook, email or PSA note shows on the task page.
        try {
            $TaskTable = Get-CippTable -tablename 'ScheduledTasks'
            $null = Update-AzDataTableEntity -Force @TaskTable -Entity @{
                PartitionKey         = $task.PartitionKey
                RowKey               = $task.RowKey
                PostExecutionResults = [string](ConvertTo-Json -Compress -Depth 5 -InputObject $PostExecutionResults)
            }
        } catch {
            Write-Information "Could not store the post-execution results: $($_.Exception.Message)"
        }
    }

    try {
        # For orchestrator-based commands, skip task state update as it will be handled by post-execution
        if ($Item.Command -in $OrchestratorBasedCommands) {
            Write-Information "Command $($Item.Command) is orchestrator-based. Skipping task state update - will be handled by post-execution."
            if (!$IsMultiTenantExecution) {
                if ($State -eq 'Failed') {
                    # The orchestrator command itself failed to dispatch - record the failure so the task isn't lost
                    Update-AzDataTableEntity -Force @Table -Entity @{
                        PartitionKey = $task.PartitionKey
                        RowKey       = $task.RowKey
                        Results      = "$results"
                        TaskState    = 'Failed'
                    }
                } else {
                    # Update task state to 'Processing' to indicate orchestration is in progress
                    Update-AzDataTableEntity -Force @Table -Entity @{
                        PartitionKey = $task.PartitionKey
                        RowKey       = $task.RowKey
                        Results      = 'Orchestration in progress'
                        TaskState    = 'Processing'
                    }
                }
            }
        } elseif ($IsMultiTenantExecution) {
            # For multi-tenant executions, skip parent task state updates
            # The PostExecution function will aggregate all results and update the parent task
            Write-Information "Multi-tenant execution for tenant $Tenant - parent task state will be updated by PostExecution"
        } elseif ($task.Recurrence -eq '0' -or [string]::IsNullOrEmpty($task.Recurrence) -or $Trigger.ExecutionMode.value -eq 'once' -or $Trigger.ExecutionMode -eq 'once') {
            Write-Information 'Recurrence empty or 0. Task is not recurring. Setting the final task state.'
            Update-AzDataTableEntity -Force @Table -Entity @{
                PartitionKey = $task.PartitionKey
                RowKey       = $task.RowKey
                Results      = "$StoredResults"
                TaskState    = $State -like 'Failed*' ? 'Failed' : 'Completed'
            }
        } else {
            $nextRunUnixTime = Get-CIPPScheduledTaskNextRun -Recurrence $task.Recurrence -ScheduledTime $task.ScheduledTime
            if ($nextRunUnixTime -eq 0) { $nextRunUnixTime = $task.ScheduledTime }
            Write-Information "The job is recurring. It was scheduled for $($task.ScheduledTime). The next runtime should be $nextRunUnixTime"
            Update-AzDataTableEntity -Force @Table -Entity @{
                PartitionKey  = $task.PartitionKey
                RowKey        = $task.RowKey
                Results       = "$StoredResults"
                TaskState     = $State -like 'Failed*' ? 'Failed - Planned' : 'Planned'
                ScheduledTime = "$nextRunUnixTime"
            }
        }
    } catch {
        Write-Warning "Failed to update task state: $($_.Exception.Message)"
        Write-Information $_.InvocationInfo.PositionMessage
    }
    Remove-Variable -Name ScheduledTaskId -Scope Script -ErrorAction SilentlyContinue
    if ($State -like 'Failed*') {
        # The failure was logged where it happened. Push-ScheduledTaskPostExecution counts this return as a failed tenant.
        return 'Task Failed.'
    }
    if ($TaskType -ne 'Alert') {
        Write-LogMessage -headers $Headers -API 'Scheduler_UserTasks' -tenant $Tenant -tenantid $TenantInfo.customerId -message "Successfully executed task: $($task.Name)" -sev Info
    }
    return 'Task Completed Successfully.'
}
