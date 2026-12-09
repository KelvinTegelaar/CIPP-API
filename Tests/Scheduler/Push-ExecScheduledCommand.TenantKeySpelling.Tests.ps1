# Pester tests for the spelling of a tenant key nested inside stored scheduled-task parameters.
#
# Stored parameters reach a command as tables whose keys are case-sensitive, so a command that reads
# $Item.TenantFilter finds nothing under "tenantFilter" and runs with no tenant. A nested tenant key is passed under
# the spelling the command reads. Parameters are given as JSON here, parsed the way the queue parses them.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Push-ExecScheduledCommand.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPScheduledTaskNextRun.ps1')

    function Set-CippScheduledTaskContext { param($TaskId, $AlertReNotify, $AlertRun, $PrivilegedUserRestricted) }
    function Set-CippUserAgentContext { param($Headers, $Source, $TaskId) }
    function Get-CippTable { param($tablename) }
    function Get-AzDataTableEntity { param($Context, $Filter) }
    function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function Write-LogMessage { param($headers, $API, $message, $sev, $tenant, $tenantid, $LogData) }
    function Send-CIPPScheduledTaskAlert { param($Results, $TaskInfo, $TenantFilter, $TaskType, $Attachments) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }

    $script:Received = $null
    $Record = { param($Read) $script:Received = $Read }
    $script:Readers = {
        param($Record)
        function Push-CIPPItemReader {
            [CmdletBinding()]
            param($Item)
            & $Record @{
                TenantFilter      = $Item.TenantFilter
                Tenant            = $Item.Tenant
                TenantId          = $Item.TenantId
                customerId        = $Item.customerId
                defaultDomainName = $Item.defaultDomainName
                TenantGUID        = $Item.TenantGUID
                Inner             = $Item.Inner.TenantFilter
                Keys              = @($Item.Keys)
            }
            return 'ok'
        }
        function Get-CIPPUserObjReader {
            [CmdletBinding()]
            param($UserObj)
            & $Record @{ tenantFilter = $UserObj.tenantFilter; Keys = @($UserObj.Keys) }
            return 'ok'
        }
        function Push-CIPPTwoSpellingReader {
            [CmdletBinding()]
            param($Item)
            & $Record @{ Upper = $Item.Tenant; Lower = $Item.tenant; Keys = @($Item.Keys) }
            return 'ok'
        }
        function Get-CIPPTenantReader {
            [CmdletBinding()]
            param($TenantFilter)
            & $Record @{ TenantFilter = $TenantFilter }
            return 'ok'
        }
        function Get-CIPPCustomerReader {
            [CmdletBinding()]
            param($customerId, $Item)
            & $Record @{ customerId = $customerId; ItemCustomerId = $Item.customerId }
            return 'ok'
        }
    }
    $null = New-Module -Name CIPPActivityTriggers -ArgumentList $Record -ScriptBlock $script:Readers | Import-Module -Force -PassThru

    . $FunctionPath

    function Invoke-Task {
        param([string]$Parameters, [string]$Tenant = 'authorized.onmicrosoft.com', [string]$TenantGroup, [string]$Command = 'Push-CIPPItemReader')
        Push-ExecScheduledCommand -Item ([pscustomobject]@{
                Command    = $Command
                Parameters = $Parameters | ConvertFrom-Json -AsHashtable
                TaskInfo   = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Name = 'Key spelling task'; Tenant = $Tenant; TenantGroup = $TenantGroup; Recurrence = '0' }
            })
    }

    # A statement that fails inside a try block ends the function, and Pester runs every test inside one. A worker has
    # none: it reports the failed statement and carries on. Cases that depend on that run in a runspace of their own.
    $script:WorkerRun = {
        param($FunctionPath, $NextRunPath, $Readers, $Command, $Parameters)
        $Seen = @{ Received = $null; Log = [System.Collections.Generic.List[string]]::new(); States = [System.Collections.Generic.List[string]]::new() }
        function Set-CippScheduledTaskContext { }
        function Set-CippUserAgentContext { }
        function Get-CippTable { @{ Context = 'stub' } }
        function Get-AzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; TaskState = 'Running' } }
        function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) $Seen.States.Add([string]$Entity.TaskState) }
        function Get-Tenants { [pscustomobject]@{ customerId = '11111111-1111-1111-1111-111111111111'; defaultDomainName = 'authorized.onmicrosoft.com' } }
        function Get-CIPPSchedulerBlockedCommands { @() }
        function Write-LogMessage { param($headers, $API, $message, $sev, $tenant, $tenantid, $LogData) $Seen.Log.Add("$sev $message") }
        function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }
        . $NextRunPath
        $null = New-Module -Name CIPPActivityTriggers -ArgumentList { param($Read) $Seen.Received = $Read } -ScriptBlock ([scriptblock]::Create($Readers)) | Import-Module -Force -PassThru
        . $FunctionPath
        $Seen.Result = Push-ExecScheduledCommand -Item ([pscustomobject]@{
                Command    = $Command
                Parameters = $Parameters | ConvertFrom-Json -AsHashtable
                TaskInfo   = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Name = 'Key spelling task'; Tenant = 'authorized.onmicrosoft.com'; Recurrence = '0' }
            })
        $Seen
    }.ToString()

    function Invoke-TaskAsWorker {
        param([string]$Parameters, [string]$Command = 'Push-CIPPItemReader')
        $Shell = [powershell]::Create()
        try {
            $Seen = $Shell.AddScript($script:WorkerRun).AddArgument($FunctionPath).AddArgument((Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPScheduledTaskNextRun.ps1')).AddArgument($script:Readers.ToString()).AddArgument($Command).AddArgument($Parameters).Invoke()[0]
            $Seen.Reported = @($Shell.Streams.Error).ForEach({ "$_" })
            $Seen
        } finally {
            $Shell.Dispose()
        }
    }
}

AfterAll {
    Remove-Module -Name CIPPActivityTriggers -Force -ErrorAction SilentlyContinue
}

Describe 'Push-ExecScheduledCommand passes a nested tenant key under the spelling the command reads' {
    BeforeEach {
        $script:Received = $null
        Mock -CommandName Set-CippScheduledTaskContext -MockWith { }
        Mock -CommandName Set-CippUserAgentContext -MockWith { }
        Mock -CommandName Get-CippTable -MockWith { @{ Context = 'stub' } }
        Mock -CommandName Update-AzDataTableEntity -MockWith { }
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith { }
        Mock -CommandName Get-Tenants -MockWith { [pscustomobject]@{ customerId = '11111111-1111-1111-1111-111111111111'; defaultDomainName = 'authorized.onmicrosoft.com' } }
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Send-CIPPScheduledTaskAlert -MockWith { }
        Mock -CommandName Get-AzDataTableEntity -MockWith { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; TaskState = 'Running' } }
    }

    It 'gives a command that reads Item.TenantFilter the task tenant when the task stores Item.tenantFilter' {
        Invoke-Task -Parameters '{"Item":{"tenantFilter":"other.onmicrosoft.com","Endpoint":"users","PartitionKey":"p1","Parameters":{}}}'

        $script:Received.TenantFilter | Should -Be 'authorized.onmicrosoft.com'
        @($script:Received.Keys | Sort-Object) | Should -BeExactly @('Endpoint', 'Parameters', 'PartitionKey', 'TenantFilter')
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match 'other\.onmicrosoft\.com' }
    }

    It 'gives a command that reads Item.<Read> the task tenant when the task stores Item.<Stored>' -ForEach @(
        @{ Stored = 'TENANTFILTER'; Read = 'TenantFilter'; Value = 'other.onmicrosoft.com'; Expected = 'authorized.onmicrosoft.com' }
        @{ Stored = 'tenant'; Read = 'Tenant'; Value = 'other.onmicrosoft.com'; Expected = 'authorized.onmicrosoft.com' }
        @{ Stored = 'tenantid'; Read = 'TenantId'; Value = '99999999-9999-9999-9999-999999999999'; Expected = '11111111-1111-1111-1111-111111111111' }
        @{ Stored = 'CustomerId'; Read = 'customerId'; Value = '99999999-9999-9999-9999-999999999999'; Expected = '11111111-1111-1111-1111-111111111111' }
        @{ Stored = 'DefaultDomainName'; Read = 'defaultDomainName'; Value = 'other.onmicrosoft.com'; Expected = 'authorized.onmicrosoft.com' }
        @{ Stored = 'tenantGuid'; Read = 'TenantGUID'; Value = '99999999-9999-9999-9999-999999999999'; Expected = '11111111-1111-1111-1111-111111111111' }
    ) {
        Invoke-Task -Parameters (@{ Item = @{ $Stored = $Value } } | ConvertTo-Json)

        $script:Received.$Read | Should -Be $Expected
        $script:Received.Keys | Should -BeExactly @($Read)
    }

    It 'passes a key that already names the task tenant under the spelling the command reads' {
        Invoke-Task -Parameters '{"Item":{"tenantFilter":"authorized.onmicrosoft.com"}}'

        $script:Received.TenantFilter | Should -Be 'authorized.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'takes the spelling from the command when the caller holds a variable named like the one it uses' {
        Set-Variable -Name CommandText -Value 'no key is read here'
        Invoke-Task -Parameters '{"Item":{"tenantFilter":"other.onmicrosoft.com"}}'

        $script:Received.TenantFilter | Should -Be 'authorized.onmicrosoft.com'
    }

    It 'passes a key in a deeper object under the spelling the command reads' {
        Invoke-Task -Parameters '{"Item":{"Inner":{"tenantFilter":"other.onmicrosoft.com"}}}'

        $script:Received.Inner | Should -Be 'authorized.onmicrosoft.com'
    }

    It 'gives a command that reads UserObj.tenantFilter the task tenant when the task stores UserObj.TenantFilter' {
        Invoke-Task -Command 'Get-CIPPUserObjReader' -Parameters '{"UserObj":{"TenantFilter":"other.onmicrosoft.com","displayName":"New user"}}'

        $script:Received.tenantFilter | Should -Be 'authorized.onmicrosoft.com'
        @($script:Received.Keys | Sort-Object) | Should -BeExactly @('displayName', 'tenantFilter')
    }

    It 'leaves a key as stored when the command reads that spelling' {
        Invoke-Task -Command 'Get-CIPPUserObjReader' -Parameters '{"UserObj":{"tenantFilter":"other.onmicrosoft.com","displayName":"New user"}}'

        $script:Received.tenantFilter | Should -Be 'authorized.onmicrosoft.com'
        $script:Received.Keys | Should -BeExactly @('tenantFilter', 'displayName')
    }

    It 'leaves a key as stored when the command reads it in two spellings' {
        Invoke-Task -Command 'Push-CIPPTwoSpellingReader' -Parameters '{"Item":{"tenant":"other.onmicrosoft.com"}}'

        $script:Received.Lower | Should -Be 'authorized.onmicrosoft.com'
        $script:Received.Keys | Should -BeExactly @('tenant')
    }

    It 'gives each member of a tenant group task its own tenant under the spelling the command reads' {
        Invoke-Task -Tenant 'group-1' -TenantGroup '{"value":"group-1","label":"Group 1","type":"Group"}' -Parameters '{"TenantFilter":"authorized.onmicrosoft.com","Item":{"tenantFilter":"other.onmicrosoft.com"}}'

        $script:Received.TenantFilter | Should -Be 'authorized.onmicrosoft.com'
        $script:Received.Keys | Should -BeExactly @('TenantFilter')
    }

    It 'does not rename nested keys for an all-tenants task' {
        Invoke-Task -Tenant 'AllTenants' -Parameters '{"Item":{"tenantFilter":"specific.onmicrosoft.com"}}'

        $script:Received.Keys | Should -BeExactly @('tenantFilter')
        $script:Received.TenantFilter | Should -BeNullOrEmpty
    }

    It 'does not rename a top-level parameter, which is bound by name in any spelling' {
        $Output = Invoke-Task -Command 'Get-CIPPCustomerReader' -Parameters '{"CUSTOMERID":"99999999-9999-9999-9999-999999999999"}' 6>&1

        $script:Received.customerId | Should -Be '11111111-1111-1111-1111-111111111111'
        "$($Output -match '^Starting task')" | Should -MatchExactly '"CUSTOMERID":"11111111-1111-1111-1111-111111111111"'
    }
}

Describe 'Push-ExecScheduledCommand and an object that stores one key in two spellings' {
    It 'keeps both keys in a nested object and sets each to the task tenant' {
        $Seen = Invoke-TaskAsWorker -Parameters '{"Item":{"tenantFilter":"other.onmicrosoft.com","TenantFilter":"second.onmicrosoft.com"}}'

        $Seen.Reported | Should -Match 'keys with different casing'
        $Seen.Result | Should -Be 'Task Completed Successfully.'
        $Seen.Received.TenantFilter | Should -Be 'authorized.onmicrosoft.com'
        $Seen.Received.Keys | Should -BeExactly @('tenantFilter', 'TenantFilter')
    }

    It 'still fails a task whose parameters hold tenantFilter beside the TenantFilter the command declares' {
        $Seen = Invoke-TaskAsWorker -Command 'Get-CIPPTenantReader' -Parameters '{"tenantFilter":"other.onmicrosoft.com","TenantFilter":"authorized.onmicrosoft.com"}'

        $Seen.Reported | Should -Match 'keys with different casing'
        $Seen.Result | Should -Be 'Task Failed.'
        $Seen.Received | Should -BeNullOrEmpty
        @($Seen.Log -match 'specified more than once').Count | Should -Be 1
        $Seen.States[-1] | Should -Be 'Failed'
    }

    It 'still runs a command that declares no tenant parameter when its parameters hold tenantFilter and TenantFilter' {
        $Seen = Invoke-TaskAsWorker -Command 'Get-CIPPCustomerReader' -Parameters '{"tenantFilter":"other.onmicrosoft.com","TenantFilter":"authorized.onmicrosoft.com","customerId":"99999999-9999-9999-9999-999999999999"}'

        $Seen.Reported | Should -Match 'keys with different casing'
        $Seen.Result | Should -Be 'Task Completed Successfully.'
        $Seen.Received.customerId | Should -Be '11111111-1111-1111-1111-111111111111'
    }
}
