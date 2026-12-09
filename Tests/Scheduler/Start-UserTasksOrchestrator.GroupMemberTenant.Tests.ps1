# A tenant group task runs once for each member. A command that declares no tenant parameter still has to run for
# that member, so a tenant id in its stored parameters becomes the member's own id. The orchestrator and the
# executor are run together here, because the tenant the executor uses is the one the orchestrator hands it.
# A task for one tenant runs for the tenant of its row, whatever its stored parameters name.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Modules = Join-Path $RepoRoot 'Modules'
    $OrchestratorPath = Get-ChildItem -Path $Modules -Recurse -Filter 'Start-UserTasksOrchestrator.ps1' -File | Select-Object -First 1 -ExpandProperty FullName
    $ExecutorPath = Get-ChildItem -Path $Modules -Recurse -Filter 'Push-ExecScheduledCommand.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    . (Join-Path $Modules 'CIPPCore/Public/Get-CIPPScheduledTaskNextRun.ps1')

    # Stubs so Mock has commands to replace.
    function Get-CippTable { param($tablename) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property) }
    function Get-AzDataTableEntity { param($Context, $Filter, $Property) }
    function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function Expand-CIPPTenantGroups { param($TenantFilter) }
    function New-CippQueueEntry { param($Name, $Reference, $TotalTasks) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant, $tenantid, $LogData) }
    function Set-CippScheduledTaskContext { param($TaskId, $AlertReNotify, $AlertRun, $PrivilegedUserRestricted) }
    function Set-CippUserAgentContext { param($Headers, $Source, $TaskId) }
    function Send-CIPPScheduledTaskAlert { param($Results, $TaskInfo, $TenantFilter, $TaskType, $Attachments) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }

    $script:Received = [System.Collections.Generic.List[string]]::new()
    $null = New-Module -Name CIPPActivityTriggers -ArgumentList (, $script:Received) -ScriptBlock {
        param($Received)
        function Get-CIPPMemberWorker {
            [CmdletBinding()]
            param($customerId)
            $Received.Add($customerId)
            return 'ok'
        }
    } | Import-Module -Force -PassThru

    . $OrchestratorPath
    . $ExecutorPath

    $script:TenantList = @(
        [pscustomobject]@{ defaultDomainName = 'a.onmicrosoft.com'; customerId = 'cust-a' }
        [pscustomobject]@{ defaultDomainName = 'b.onmicrosoft.com'; customerId = 'cust-b' }
        [pscustomobject]@{ defaultDomainName = 'c.onmicrosoft.com'; customerId = 'cust-c' }
    )

    function New-TaskRow {
        param([hashtable]$Overrides = @{})
        $Row = @{
            PartitionKey  = 'ScheduledTask'
            RowKey        = 'task-1'
            Name          = 'Member tenant fixture'
            Command       = 'Get-CIPPMemberWorker'
            Parameters    = '{"customerId":"cust-c"}'
            ScheduledTime = 1
            TaskState     = 'Planned'
            Recurrence    = '0'
            ETag          = 'etag-1'
        }
        foreach ($Key in $Overrides.Keys) { $Row[$Key] = $Overrides[$Key] }
        [pscustomobject]$Row
    }
}

AfterAll {
    Remove-Module -Name CIPPActivityTriggers -Force -ErrorAction SilentlyContinue
}

Describe 'A task whose command takes only customerId' {
    BeforeEach {
        $script:Received.Clear()
        $script:Started = [System.Collections.Generic.List[object]]::new()
        $script:Claim = $null
        Mock Get-CippTable { @{ Context = 'stub' } }
        Mock Update-AzDataTableEntity { if ($Entity.ExecutedTime) { $script:Claim = $Entity.ExecutedTime } }
        Mock Add-CIPPAzDataTableEntity {}
        Mock Get-AzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; TaskState = 'Pending'; ExecutedTime = $script:Claim } }
        Mock Get-Tenants { if ($TenantFilter) { $script:TenantList.Where({ $TenantFilter -in $_.defaultDomainName, $_.customerId }) } else { $script:TenantList } }
        Mock New-CippQueueEntry { [pscustomobject]@{ RowKey = 'queue-1' } }
        Mock Write-LogMessage {}
        Mock Set-CippScheduledTaskContext {}
        Mock Set-CippUserAgentContext {}
        Mock Send-CIPPScheduledTaskAlert {}
        Mock Start-CIPPOrchestrator { foreach ($Item in @($InputObject.Batch)) { $script:Started.Add($Item) } }
        Mock Expand-CIPPTenantGroups {
            [pscustomobject]@{ value = 'a.onmicrosoft.com'; type = 'Tenant' }
            [pscustomobject]@{ value = 'b.onmicrosoft.com'; type = 'Tenant' }
        }
    }

    It 'runs a tenant group task for each member with that member''s tenant id' {
        Mock Get-CIPPAzDataTableEntity { New-TaskRow @{ Tenant = 'group-1'; TenantGroup = '{"value":"group-1","label":"Group 1","type":"Group"}' } }

        Start-UserTasksOrchestrator
        foreach ($Item in $script:Started) { $null = Push-ExecScheduledCommand -Item $Item }

        $script:Received | Sort-Object | Should -Be @('cust-a', 'cust-b')
    }

    It 'runs an All Tenants task for each tenant with the stored tenant id' {
        Mock Get-CIPPAzDataTableEntity { New-TaskRow @{ Tenant = 'AllTenants' } }

        Start-UserTasksOrchestrator
        foreach ($Item in $script:Started) { $null = Push-ExecScheduledCommand -Item $Item }

        $script:Received | Should -Be @('cust-c', 'cust-c', 'cust-c')
    }

    It 'runs a task for one tenant with that tenant''s id when its stored parameters hold <Name>' -ForEach @(
        @{ Name = 'a TenantFilter naming another tenant'; Stored = '"TenantFilter":"c.onmicrosoft.com"' }
        @{ Name = 'a tenantFilter naming another tenant'; Stored = '"tenantFilter":"c.onmicrosoft.com"' }
        @{ Name = 'a TenantFilter of AllTenants'; Stored = '"TenantFilter":"AllTenants"' }
        @{ Name = 'an empty TenantFilter'; Stored = '"TenantFilter":""' }
    ) {
        Mock Get-CIPPAzDataTableEntity { New-TaskRow @{ Tenant = 'a.onmicrosoft.com'; Parameters = "{$Stored,`"customerId`":`"cust-c`"}" } }

        Start-UserTasksOrchestrator
        foreach ($Item in $script:Started) { $null = Push-ExecScheduledCommand -Item $Item }

        $script:Received | Should -Be @('cust-a')
    }

    It 'runs a task stored as <_> once' -ForEach @('No tenant', 'PartnerTenant') {
        $Placeholder = $_
        Mock Get-CIPPAzDataTableEntity { New-TaskRow @{ Tenant = $Placeholder; Parameters = '{}' } }

        Start-UserTasksOrchestrator
        foreach ($Item in $script:Started) { $null = Push-ExecScheduledCommand -Item $Item }

        $script:Received.Count | Should -Be 1
    }
}
