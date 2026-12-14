# A stored task runs only when its row names a tenant, a tenant group or All Tenants.

BeforeAll {
    . (Join-Path $PSScriptRoot '../../Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Start-UserTasksOrchestrator.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    # Stubs so Mock has commands to replace.
    function Get-CippTable { param($tablename) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property) }
    function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function New-CippQueueEntry { param($Name, $Reference, $TotalTasks) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Get-CIPPScheduledTaskNextRun { param($Recurrence, $ScheduledTime) }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant, $tenantid, $LogData) }
    function Get-CIPPFixture { param($TenantFilter) }

    . $FunctionPath

    function New-TaskRow {
        param([hashtable]$Overrides = @{})
        $Row = @{
            PartitionKey  = 'ScheduledTask'
            RowKey        = 'task-1'
            Name          = 'Fixture'
            Command       = 'Get-CIPPFixture'
            Parameters    = '{}'
            ScheduledTime = '1'
            TaskState     = 'Planned'
            Recurrence    = '0'
            ETag          = 'etag-1'
        }
        foreach ($Key in $Overrides.Keys) { $Row[$Key] = $Overrides[$Key] }
        [pscustomobject]$Row
    }
}

Describe 'Start-UserTasksOrchestrator requires a tenant on the task' {
    BeforeEach {
        $script:Started = [System.Collections.Generic.List[object]]::new()
        $script:Updates = [System.Collections.Generic.List[object]]::new()
        Mock Get-CippTable { @{ Context = 'stub' } }
        Mock Update-AzDataTableEntity { $script:Updates.Add($Entity) }
        Mock Get-Tenants { [pscustomobject]@{ defaultDomainName = 'a.onmicrosoft.com'; customerId = '11111111-1111-1111-1111-111111111111' } }
        Mock Get-CIPPScheduledTaskNextRun { 0 }
        Mock New-CippQueueEntry { [pscustomobject]@{ RowKey = 'queue-1' } }
        Mock Write-LogMessage {}
        Mock Start-CIPPOrchestrator { foreach ($Item in @($InputObject.Batch)) { $script:Started.Add($Item) } }
    }

    It 'does not run a task whose tenant is <Name>' -ForEach @(
        @{ Name = 'missing'; Row = @{} }
        @{ Name = 'empty'; Row = @{ Tenant = '' } }
        @{ Name = 'spaces'; Row = @{ Tenant = '   ' } }
        @{ Name = 'empty on a recurring task'; Row = @{ Tenant = ''; Recurrence = '1d' } }
        @{ Name = 'empty on a run now'; Row = @{ Tenant = '' }; TaskId = 'task-1' }
    ) {
        Mock Get-CIPPAzDataTableEntity { New-TaskRow $Row }

        Start-UserTasksOrchestrator -TaskId $TaskId

        $script:Started.Count | Should -Be 0
        $script:Updates[-1].TaskState | Should -Be 'Failed'
        $script:Updates[-1].Results | Should -Be 'Task not run: this task has no tenant. Edit the task and choose a tenant, a tenant group or All Tenants.'
        Should -Invoke Write-LogMessage -Times 1 -ParameterFilter { $Sev -eq 'Warning' -and $message -match 'no tenant' }
    }

    It 'runs a task whose tenant is <Tenant>' -ForEach @(
        @{ Tenant = 'a.onmicrosoft.com' }
        @{ Tenant = '11111111-1111-1111-1111-111111111111' }
        @{ Tenant = 'AllTenants' }
        @{ Tenant = 'No tenant' }
        @{ Tenant = 'PartnerTenant' }
    ) {
        Mock Get-CIPPAzDataTableEntity { New-TaskRow @{ Tenant = $Tenant } }

        Start-UserTasksOrchestrator

        $script:Started.Count | Should -Be 1
        $script:Updates.TaskState | Should -Not -Contain 'Failed'
    }
}
