# Pester tests for tenant values nested inside stored scheduled-task parameters.
#
# Activity functions take the tenant inside an object parameter (-Item). Stored parameters are user input, so a
# tenant carried there must be forced to the task's own tenant exactly like a top-level -TenantFilter is.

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
    $Record = { param($Item, $Requests) $script:Received = @{ Item = $Item; Requests = $Requests } }
    $null = New-Module -Name CIPPActivityTriggers -ArgumentList $Record -ScriptBlock {
        param($Record)
        function Push-CIPPItemWorker {
            [CmdletBinding()]
            param($Item, $Requests)
            & $Record $Item $Requests
            return 'ok'
        }
        function Get-CIPPCustomerWorker {
            [CmdletBinding()]
            param($customerId)
            & $Record @{ customerId = $customerId }
            return 'ok'
        }
    } | Import-Module -Force -PassThru

    . $FunctionPath

    function Invoke-Task {
        param([hashtable]$Parameters, [string]$Tenant = 'authorized.onmicrosoft.com', [string]$Command = 'Push-CIPPItemWorker')
        Push-ExecScheduledCommand -Item ([pscustomobject]@{
                Command    = $Command
                Parameters = $Parameters
                TaskInfo   = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Name = 'Nested tenant task'; Tenant = $Tenant; Recurrence = '0' }
            })
    }
}

AfterAll {
    Remove-Module -Name CIPPActivityTriggers -Force -ErrorAction SilentlyContinue
}

Describe 'Push-ExecScheduledCommand forces tenants nested in parameters' {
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

    It 'replaces Item.<_> naming another tenant with the task tenant' -ForEach @('TenantFilter', 'Tenant', 'tenantfilter', 'defaultDomainName') {
        Invoke-Task -Parameters @{ Item = @{ $_ = 'victim.onmicrosoft.com'; Name = 'Domains' } }

        $script:Received.Item.$_ | Should -Be 'authorized.onmicrosoft.com'
        $script:Received.Item.Name | Should -Be 'Domains'
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match 'victim\.onmicrosoft\.com' }
    }

    It 'replaces Item.<_> naming another tenant with the task tenant id' -ForEach @('TenantId', 'customerId', 'TenantGUID') {
        Invoke-Task -Parameters @{ Item = @{ $_ = '99999999-9999-9999-9999-999999999999' } }

        $script:Received.Item.$_ | Should -Be '11111111-1111-1111-1111-111111111111'
    }

    It 'replaces the value of a selector-shaped tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @{ value = 'victim.onmicrosoft.com'; label = 'Victim' } } }

        $script:Received.Item.TenantFilter.value | Should -Be 'authorized.onmicrosoft.com'
    }

    It 'replaces a list under Item.<_> naming another tenant with the task tenant' -ForEach @('TenantFilter', 'Tenant', 'tenantfilter') {
        Invoke-Task -Parameters @{ Item = @{ $_ = @('other.onmicrosoft.com') } }

        $script:Received.Item.$_ | Should -BeExactly 'authorized.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match 'other\.onmicrosoft\.com' }
    }

    It 'replaces a list that names the task tenant beside another tenant with the task tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @('authorized.onmicrosoft.com', 'other.onmicrosoft.com') } }

        $script:Received.Item.TenantFilter | Should -BeExactly 'authorized.onmicrosoft.com'
    }

    It 'replaces a list under Item.customerId naming another tenant with the task tenant id' {
        Invoke-Task -Parameters @{ Item = @{ customerId = @('99999999-9999-9999-9999-999999999999') } }

        $script:Received.Item.customerId | Should -BeExactly '11111111-1111-1111-1111-111111111111'
    }

    It 'replaces a list held as the value of a selector-shaped tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @{ value = @('other.onmicrosoft.com'); label = 'Other' } } }

        $script:Received.Item.TenantFilter.value | Should -BeExactly 'authorized.onmicrosoft.com'
    }

    It 'replaces a list of selector-shaped tenants naming another tenant with the task tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @(@{ value = 'other.onmicrosoft.com'; label = 'Other' }) } }

        $script:Received.Item.TenantFilter | Should -BeExactly 'authorized.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match 'other\.onmicrosoft\.com' }
    }

    It 'replaces a list that holds the task tenant as a selector beside another tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @(@{ value = 'authorized.onmicrosoft.com' }, 'other.onmicrosoft.com') } }

        $script:Received.Item.TenantFilter | Should -BeExactly 'authorized.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match 'other\.onmicrosoft\.com' }
    }

    It 'replaces such a list held as the value of a selector-shaped tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @{ value = @(@{ value = 'authorized.onmicrosoft.com' }, 'other.onmicrosoft.com'); label = 'Two' } } }

        $script:Received.Item.TenantFilter.value | Should -BeExactly 'authorized.onmicrosoft.com'
    }

    It 'replaces a list nested in a list that names another tenant, <Name>' -ForEach @(
        @{ Name = 'under the key'; Stored = '{"Item":{"TenantFilter":[[{"value":"authorized.onmicrosoft.com"},"other.onmicrosoft.com"]]}}'; Selector = $false }
        @{ Name = 'as a selector value'; Stored = '{"Item":{"TenantFilter":{"value":[[{"value":"authorized.onmicrosoft.com"},"other.onmicrosoft.com"]]}}}'; Selector = $true }
    ) {
        Invoke-Task -Parameters ($Stored | ConvertFrom-Json -AsHashtable)

        $Read = if ($Selector) { $script:Received.Item.TenantFilter.value } else { $script:Received.Item.TenantFilter }
        $Read | Should -BeExactly 'authorized.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match 'other\.onmicrosoft\.com' }
    }

    It 'replaces a selector value whatever the letter case of its key, <Name>' -ForEach @(
        @{ Name = 'Value'; Stored = '{"Item":{"TenantFilter":{"Value":"other.onmicrosoft.com"}}}'; Keys = @('Value') }
        @{ Name = 'VALUE in a list'; Stored = '{"Item":{"TenantFilter":[{"VALUE":"other.onmicrosoft.com"}]}}'; Keys = @() }
        @{ Name = 'Value inside value'; Stored = '{"Item":{"TenantFilter":{"value":{"Value":{"value":"other.onmicrosoft.com"}}}}}'; Keys = @('value') }
    ) {
        Invoke-Task -Parameters ($Stored | ConvertFrom-Json -AsHashtable)

        $Read = $script:Received.Item.TenantFilter
        if ($Keys.Count -eq 0) { $Read | Should -BeExactly 'authorized.onmicrosoft.com' }
        foreach ($Key in $Keys) { $Read[$Key] | Should -BeExactly 'authorized.onmicrosoft.com' }
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match 'other\.onmicrosoft\.com' }
    }

    It 'leaves a selector inside a selector alone when it names the task tenant' {
        Invoke-Task -Parameters ('{"Item":{"TenantFilter":{"value":{"value":{"value":"authorized.onmicrosoft.com"}}}}}' | ConvertFrom-Json -AsHashtable)

        $script:Received.Item.TenantFilter.value.value.value | Should -BeExactly 'authorized.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'checks the other tenant keys of an object that also has a value key, when value is <Value>' -ForEach @(
        @{ Value = 'authorized.onmicrosoft.com' }
        @{ Value = 'other.onmicrosoft.com' }
    ) {
        Invoke-Task -Parameters @{ Item = @{ Tenant = @{ value = $Value; TenantFilter = 'second.onmicrosoft.com'; customerId = '99999999-9999-9999-9999-999999999999' } } }

        $script:Received.Item.Tenant.value | Should -BeExactly 'authorized.onmicrosoft.com'
        $script:Received.Item.Tenant.TenantFilter | Should -BeExactly 'authorized.onmicrosoft.com'
        $script:Received.Item.Tenant.customerId | Should -BeExactly '11111111-1111-1111-1111-111111111111'
    }

    It 'replaces a number under a tenant key with the task tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = 42 } }

        $script:Received.Item.TenantFilter | Should -BeExactly 'authorized.onmicrosoft.com'
    }

    It 'leaves a list alone when every entry names the task tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @('authorized.onmicrosoft.com', @{ value = '11111111-1111-1111-1111-111111111111' }) } }

        @($script:Received.Item.TenantFilter).Count | Should -Be 2
        Should -Invoke -CommandName Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'leaves a one-entry list alone when it already names the task tenant' {
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = @('authorized.onmicrosoft.com') } }

        @($script:Received.Item.TenantFilter) | Should -BeExactly @('authorized.onmicrosoft.com')
        Should -Invoke -CommandName Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'still walks a tenant object held under a tenant key' {
        Invoke-Task -Parameters @{ Item = @{ Tenant = @{ defaultDomainName = 'other.onmicrosoft.com'; customerId = '99999999-9999-9999-9999-999999999999'; displayName = 'Other' } } }

        $script:Received.Item.Tenant.defaultDomainName | Should -BeExactly 'authorized.onmicrosoft.com'
        $script:Received.Item.Tenant.customerId | Should -BeExactly '11111111-1111-1111-1111-111111111111'
        $script:Received.Item.Tenant.displayName | Should -BeExactly 'Other'
    }

    It 'checks the other tenant keys of an object in a list under a tenant key' {
        Invoke-Task -Parameters @{ Item = @{ Tenant = @(@{ value = 'authorized.onmicrosoft.com'; customerId = '99999999-9999-9999-9999-999999999999'; TenantFilter = 'other.onmicrosoft.com' }) } }

        @($script:Received.Item.Tenant)[0].value | Should -Be 'authorized.onmicrosoft.com'
        @($script:Received.Item.Tenant)[0].customerId | Should -Be '11111111-1111-1111-1111-111111111111'
        @($script:Received.Item.Tenant)[0].TenantFilter | Should -Be 'authorized.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'leaves a nested tenant alone when it is the initial domain of the task tenant' {
        Mock -CommandName Get-Tenants -MockWith { [pscustomobject]@{ customerId = '11111111-1111-1111-1111-111111111111'; defaultDomainName = 'authorized.onmicrosoft.com'; initialDomainName = 'authorized-first.onmicrosoft.com' } }
        Invoke-Task -Parameters @{ Item = @{ TenantFilter = 'authorized-first.onmicrosoft.com' } }

        $script:Received.Item.TenantFilter | Should -Be 'authorized-first.onmicrosoft.com'
        Should -Invoke -CommandName Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'reaches tenants inside arrays and deeper objects' {
        Invoke-Task -Parameters @{ Requests = @(@{ TenantFilter = 'victim.onmicrosoft.com'; Inner = @{ Tenant = 'victim2.onmicrosoft.com' } }) }

        @($script:Received.Requests)[0].TenantFilter | Should -Be 'authorized.onmicrosoft.com'
        @($script:Received.Requests)[0].Inner.Tenant | Should -Be 'authorized.onmicrosoft.com'
    }

    It 'leaves a nested tenant alone when it already is the task tenant, by <Name>' -ForEach @(
        @{ Name = 'domain'; Key = 'TenantFilter'; Value = 'authorized.onmicrosoft.com' }
        @{ Name = 'id'; Key = 'TenantFilter'; Value = '11111111-1111-1111-1111-111111111111' }
        @{ Name = 'id under customerId'; Key = 'customerId'; Value = '11111111-1111-1111-1111-111111111111' }
        @{ Name = 'domain under defaultDomainName'; Key = 'defaultDomainName'; Value = 'authorized.onmicrosoft.com' }
        @{ Name = 'id under TenantGUID'; Key = 'TenantGUID'; Value = '11111111-1111-1111-1111-111111111111' }
    ) {
        Invoke-Task -Parameters @{ Item = @{ $Key = $Value } }

        $script:Received.Item.$Key | Should -Be $Value
        Should -Invoke -CommandName Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'leaves unrelated keys alone' {
        Invoke-Task -Parameters @{ Item = @{ partnerTenantId = '22222222-2222-2222-2222-222222222222'; id = 'abc'; Roles = @('a', 'b') } }

        $script:Received.Item.partnerTenantId | Should -Be '22222222-2222-2222-2222-222222222222'
        $script:Received.Item.id | Should -Be 'abc'
        @($script:Received.Item.Roles) | Should -Be @('a', 'b')
    }

    It 'does not rewrite nested tenants for an all-tenants task' {
        Invoke-Task -Tenant 'AllTenants' -Parameters @{ Item = @{ TenantFilter = 'specific.onmicrosoft.com' } }

        $script:Received.Item.TenantFilter | Should -Be 'specific.onmicrosoft.com'
    }

    It 'replaces a top-level customerId naming another tenant with the task tenant id' {
        Invoke-Task -Command 'Get-CIPPCustomerWorker' -Parameters @{ customerId = '99999999-9999-9999-9999-999999999999' }

        $script:Received.Item.customerId | Should -Be '11111111-1111-1111-1111-111111111111'
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $sev -eq 'Error' -and $message -match '99999999-9999-9999-9999-999999999999' }
    }

    It 'leaves a top-level customerId alone when it already is the task tenant' {
        Invoke-Task -Command 'Get-CIPPCustomerWorker' -Parameters @{ customerId = '11111111-1111-1111-1111-111111111111' }

        $script:Received.Item.customerId | Should -Be '11111111-1111-1111-1111-111111111111'
        Should -Invoke -CommandName Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'does not rewrite a top-level customerId for an all-tenants task' {
        Invoke-Task -Tenant 'AllTenants' -Command 'Get-CIPPCustomerWorker' -Parameters @{ customerId = '99999999-9999-9999-9999-999999999999' }

        $script:Received.Item.customerId | Should -Be '99999999-9999-9999-9999-999999999999'
    }
}
