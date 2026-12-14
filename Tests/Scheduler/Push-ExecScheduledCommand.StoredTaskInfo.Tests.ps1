BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Push-ExecScheduledCommand.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    function Set-CippScheduledTaskContext { param($TaskId, $AlertReNotify, $AlertRun, $PrivilegedUserRestricted) }
    function Set-CippUserAgentContext { param($Headers, $Source, $TaskId) }
    function Get-CippTable { param($tablename) }
    function Get-AzDataTableEntity { param($Context, $Filter, $Property) }
    function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function Get-CIPPScheduledTaskNextRun { param($Recurrence, $ScheduledTime) 5000 }
    function Get-CippException { param($Exception) }
    function Write-LogMessage { param($headers, $API, $message, $sev, $tenant, $tenantid, $LogData) }
    function Send-CIPPScheduledTaskAlert { param($Results, $TaskInfo, $TenantFilter, $TaskType, $Attachments) }
    function Get-DeltaQueryUrl { param($TenantFilter, $PartitionKey) }
    function New-GraphDeltaQuery { param($DeltaUrl, $TenantFilter, $PartitionKey) }
    function Test-DeltaQueryConditions { param($Query, $Trigger, $TenantFilter, $LastTrigger) }

    # The jobs live in a module named CIPPCore so the run path accepts them, by plain and by module-qualified name.
    $script:Received = [System.Collections.Generic.List[object]]::new()
    $null = New-Module -Name CIPPCore -ArgumentList (, $script:Received) -ScriptBlock {
        param($Received)
        function Invoke-CIPPOffboardingJob { param($TenantFilter, $Username, $TaskInfo) $Received.Add([pscustomobject]@{ TaskId = $TaskInfo.RowKey }); 'started' }
        function Invoke-CIPPOnboardingJob { param($TenantFilter, $Username, $TaskInfo) $Received.Add([pscustomobject]@{ TaskId = $TaskInfo.RowKey }); 'done' }
    } | Import-Module -Force -PassThru

    . $FunctionPath

    function New-TaskItem([string]$Command, [bool]$PerResource, [string]$StoredKey) {
        $TaskInfo = [pscustomobject]@{
            PartitionKey  = 'ScheduledTask'
            RowKey        = 'task-1'
            Name          = 'Job for a user'
            Command       = $Command
            Tenant        = 'a.onmicrosoft.com'
            Recurrence    = '0'
            ScheduledTime = '1000'
            TaskState     = 'Pending'
            PostExecution = ''
        }
        if ($PerResource) { $TaskInfo | Add-Member -NotePropertyName Trigger -NotePropertyValue (@{ Type = 'DeltaQuery'; ExecutePerResource = $true } | ConvertTo-Json -Compress) }
        $Parameters = @{ TenantFilter = 'a.onmicrosoft.com'; Username = $(if ($PerResource) { '%userPrincipalName%' } else { 'pat@a.onmicrosoft.com' }) }
        if ($StoredKey) { $Parameters[$StoredKey] = @{ PartitionKey = 'ScheduledTask'; RowKey = 'task-2' } }
        [pscustomobject]@{ Command = $Command; Parameters = $Parameters; TaskInfo = $TaskInfo }
    }
}

AfterAll {
    Remove-Module -Name CIPPCore -Force -ErrorAction SilentlyContinue
}

Describe 'Push-ExecScheduledCommand and a task record in the stored parameters' {
    BeforeEach {
        $script:Received.Clear()
        Mock Set-CippScheduledTaskContext {}
        Mock Set-CippUserAgentContext {}
        Mock Get-CippTable { @{ Context = 'stub' } }
        Mock Get-AzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; TaskState = 'Pending' } }
        Mock Update-AzDataTableEntity {}
        Mock Add-CIPPAzDataTableEntity {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = 'cust-a' } }
        Mock Get-CippException { @{ NormalizedError = $Exception.Exception.Message } }
        Mock Write-LogMessage {}
        Mock Send-CIPPScheduledTaskAlert {}
        Mock Get-DeltaQueryUrl { 'https://graph.example/delta' }
        Mock New-GraphDeltaQuery { @{ value = @() } }
        Mock Test-DeltaQueryConditions { @{ ConditionsMet = $true; MatchedData = @(@{ userPrincipalName = 'pat@a.onmicrosoft.com' }, @{ userPrincipalName = 'sam@a.onmicrosoft.com' }) } }
    }

    It 'runs <Command> on <Run> without the task its stored <StoredKey> names' -ForEach @(
        foreach ($Command in 'Invoke-CIPPOffboardingJob', 'CIPPCore\Invoke-CIPPOffboardingJob') {
            foreach ($StoredKey in 'TaskInfo', 'taskinfo') {
                @{ Command = $Command; StoredKey = $StoredKey; PerResource = $false; Run = 'an ordinary run'; Expected = @($(if ($Command -like '*\*') { $null } else { 'task-1' })) }
                @{ Command = $Command; StoredKey = $StoredKey; PerResource = $true; Run = 'a per-resource run'; Expected = @($null, $null) }
            }
        }
    ) {
        $null = Push-ExecScheduledCommand -Item (New-TaskItem -Command $Command -PerResource $PerResource -StoredKey $StoredKey)

        $script:Received.Count | Should -Be $Expected.Count
        @($script:Received.TaskId) | Should -Be $Expected
    }

    It 'still hands <Command> its own task on an ordinary run' -ForEach @(
        @{ Command = 'Invoke-CIPPOffboardingJob' }
        @{ Command = 'Invoke-CIPPOnboardingJob' }
    ) {
        $null = Push-ExecScheduledCommand -Item (New-TaskItem -Command $Command)

        @($script:Received.TaskId) | Should -Be @('task-1')
    }
}
