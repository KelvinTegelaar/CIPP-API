# A stored task is refused when the function its command resolves to is on the scheduler block list, however the
# stored text names that function. Commands that are not on the list keep running, with or without a module name.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Push-ExecScheduledCommand.ps1' -File -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $FunctionPath) { throw 'Could not locate Push-ExecScheduledCommand.ps1 under Modules/' }

    function Set-CippScheduledTaskContext { param($TaskId, $AlertReNotify, $AlertRun, $PrivilegedUserRestricted) }
    function Set-CippUserAgentContext { param($Headers, $Source, $TaskId) }
    function Get-CippTable { param($tablename) }
    function Get-AzDataTableEntity { param($Context, $Filter, $Property) }
    function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter) }
    function Get-CIPPSchedulerBlockedCommands { }
    function Get-CIPPScheduledTaskNextRun { param($Recurrence, $ScheduledTime) }
    function Get-CippException { param($Exception) }
    function Write-LogMessage { param($headers, $API, $message, $sev, $tenant, $tenantid, $LogData) }
    function Send-CIPPScheduledTaskAlert { param($Results, $TaskInfo, $TenantFilter, $TaskType, $Attachments) }
    # The executor only runs functions from the CIPP modules, so the commands live in a module of that name.
    $script:CommandModule = New-Module -Name CIPPCore -ScriptBlock {
        $script:Ran = [System.Collections.Generic.List[string]]::new()
        function Get-GraphToken { param($TenantFilter) $script:Ran.Add('Get-GraphToken') }
        function Clear-CIPPImmutableID { param($TenantFilter) $script:Ran.Add('Clear-CIPPImmutableID') }
    } | Import-Module -Force -PassThru

    . $FunctionPath

    function New-TaskItem {
        param([string]$Command)
        [pscustomobject]@{
            Command    = $Command
            Parameters = @{ TenantFilter = 'a.onmicrosoft.com' }
            TaskInfo   = [pscustomobject]@{
                PartitionKey  = 'ScheduledTask'
                RowKey        = 'task-1'
                Name          = 'Stored task'
                Command       = $Command
                Tenant        = 'a.onmicrosoft.com'
                Recurrence    = '0'
                ScheduledTime = '1000'
                TaskState     = 'Pending'
            }
        }
    }
}

AfterAll {
    Remove-Module -Name CIPPCore -Force -ErrorAction SilentlyContinue
}

Describe 'Push-ExecScheduledCommand block list' {
    BeforeEach {
        $script:Writes = [System.Collections.Generic.List[object]]::new()
        & $script:CommandModule { $script:Ran.Clear() }
        Mock Set-CippScheduledTaskContext {}
        Mock Set-CippUserAgentContext {}
        Mock Get-CippTable { @{ Context = 'stub' } }
        Mock Get-AzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; TaskState = 'Pending' } }
        Mock Update-AzDataTableEntity { $script:Writes.Add($Entity) }
        Mock Add-CIPPAzDataTableEntity {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = 'cust-a' } }
        Mock Get-CIPPSchedulerBlockedCommands { @('Get-GraphToken') }
        Mock Write-LogMessage {}
        Mock Send-CIPPScheduledTaskAlert {}
    }

    It 'refuses the stored command "<Stored>", which resolves to a function on the list' -ForEach @(
        @{ Stored = 'Get-GraphToken' }
        @{ Stored = 'CIPPCore\Get-GraphToken' }
        @{ Stored = 'global:Get-GraphToken' }
        @{ Stored = 'GraphToken' }
    ) {
        $null = Push-ExecScheduledCommand -Item (New-TaskItem -Command $Stored)

        & $script:CommandModule { $script:Ran.Count } | Should -Be 0
        $script:Writes[-1].TaskState | Should -Be 'Failed'
        $script:Writes[-1].Results | Should -Be "Task blocked: '$Stored' is not permitted to run as a scheduled task."
    }

    It 'still runs the stored command "<Stored>", which is not on the list' -ForEach @(
        @{ Stored = 'Clear-CIPPImmutableID' }
        @{ Stored = 'CIPPCore\Clear-CIPPImmutableID' }
    ) {
        $Result = Push-ExecScheduledCommand -Item (New-TaskItem -Command $Stored)

        & $script:CommandModule { $script:Ran } | Should -Be @('Clear-CIPPImmutableID')
        $Result | Should -Be 'Task Completed Successfully.'
        $script:Writes[-1].TaskState | Should -Be 'Completed'
    }
}
