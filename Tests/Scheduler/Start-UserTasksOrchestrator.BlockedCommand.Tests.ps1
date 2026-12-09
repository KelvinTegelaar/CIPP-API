# A stored task is not dispatched when the function its command resolves to is on the scheduler block list, however
# the stored text names that function. Commands that are not on the list are dispatched with their stored text.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Start-UserTasksOrchestrator.ps1' -File -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $FunctionPath) { throw 'Could not locate Start-UserTasksOrchestrator.ps1 under Modules/' }

    function Get-CippTable { param($tablename) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property) }
    function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPSchedulerBlockedCommands { }
    function New-CippQueueEntry { param($Name, $Reference, $TotalTasks) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Get-CIPPScheduledTaskNextRun { param($Recurrence, $ScheduledTime) }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant, $tenantid, $LogData) }
    $null = New-Module -Name CIPPCore -ScriptBlock {
        function Get-GraphToken { param($TenantFilter) }
        function Clear-CIPPImmutableID { param($TenantFilter) }
    } | Import-Module -Force -PassThru

    . $FunctionPath

    function New-TaskRow {
        param([string]$Command)
        [pscustomobject]@{
            PartitionKey  = 'ScheduledTask'
            RowKey        = 'task-1'
            Name          = 'Stored task'
            Command       = $Command
            Parameters    = '{}'
            ScheduledTime = '1'
            TaskState     = 'Planned'
            Recurrence    = '0'
            Tenant        = 'a.onmicrosoft.com'
            ETag          = 'etag-1'
            Timestamp     = [datetimeoffset]::UtcNow.AddMinutes(-5)
        }
    }
}

AfterAll {
    Remove-Module -Name CIPPCore -Force -ErrorAction SilentlyContinue
}

Describe 'Start-UserTasksOrchestrator block list' {
    BeforeEach {
        $script:Started = [System.Collections.Generic.List[object]]::new()
        $script:Writes = [System.Collections.Generic.List[object]]::new()
        Mock Get-CippTable { @{ Context = 'stub' } }
        Mock Update-AzDataTableEntity { $script:Writes.Add($Entity) }
        Mock Get-Tenants { [pscustomobject]@{ defaultDomainName = 'a.onmicrosoft.com'; customerId = 'cust-a' } }
        Mock Get-CIPPSchedulerBlockedCommands { @('Get-GraphToken') }
        Mock New-CippQueueEntry { [pscustomobject]@{ RowKey = 'queue-1' } }
        Mock Write-LogMessage {}
        Mock Start-CIPPOrchestrator { foreach ($Item in @($InputObject.Batch)) { $script:Started.Add($Item) } }
    }

    It 'does not dispatch the stored command "<Stored>", which resolves to a function on the list' -ForEach @(
        @{ Stored = 'Get-GraphToken' }
        @{ Stored = 'CIPPCore\Get-GraphToken' }
        @{ Stored = 'global:Get-GraphToken' }
        @{ Stored = 'GraphToken' }
    ) {
        Mock Get-CIPPAzDataTableEntity { New-TaskRow -Command $Stored }

        Start-UserTasksOrchestrator

        $script:Started.Count | Should -Be 0
        $script:Writes[-1].TaskState | Should -Be 'Failed'
        $script:Writes[-1].Results | Should -Be "Task blocked: '$Stored' is not permitted to run as a scheduled task."
    }

    It 'still dispatches the stored command "<Stored>", which is not on the list' -ForEach @(
        @{ Stored = 'Clear-CIPPImmutableID' }
        @{ Stored = 'CIPPCore\Clear-CIPPImmutableID' }
    ) {
        Mock Get-CIPPAzDataTableEntity { New-TaskRow -Command $Stored }

        Start-UserTasksOrchestrator

        $script:Started.Count | Should -Be 1
        $script:Started[0].Command | Should -Be $Stored
    }
}
