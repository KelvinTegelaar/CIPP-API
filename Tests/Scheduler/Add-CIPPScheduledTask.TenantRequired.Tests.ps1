# A scheduled task is stored only when it names a tenant, a tenant group or All Tenants.

BeforeAll {
    # Outside a request, as background callers run.
    function Get-CippRequestAllowedPermissions { }
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Add-CIPPScheduledTask.ps1'

    # Stubs so Mock has commands to replace.
    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CippQueueMessage { param($Cmdlet, $Parameters) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function Get-CIPPScheduledTaskNextRun { param($Recurrence, $ScheduledTime, [switch]$Due) 0 }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }
    function Get-NormalizedError { param($Message) $Message }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant, $tenantid, $LogData) }
    function Resolve-CIPPCommand { param($Name) }

    . $FunctionPath
}

Describe 'Add-CIPPScheduledTask requires a tenant' {
    BeforeEach {
        $script:Persisted = [System.Collections.Generic.List[object]]::new()
        Mock -CommandName Get-CIPPTable -MockWith { @{ Context = 'stub' } }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $null }
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith { $script:Persisted.Add($Entity) }
        Mock -CommandName Add-CippQueueMessage -MockWith { }
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Resolve-CIPPCommand -MockWith { [pscustomobject]@{ Name = $Name; ModuleName = 'CIPPCore' } }
    }

    It 'does not store a task whose tenant is <Name>' -ForEach @(
        @{ Name = 'missing' }
        @{ Name = 'null'; TenantFilter = $null }
        @{ Name = 'empty'; TenantFilter = '' }
        @{ Name = 'spaces'; TenantFilter = '   ' }
        @{ Name = 'an empty list'; TenantFilter = @() }
        @{ Name = 'a list of empty values'; TenantFilter = @('', ' ') }
        @{ Name = 'an empty object'; TenantFilter = [pscustomobject]@{} }
        @{ Name = 'a list holding an empty list'; TenantFilter = @(, @()) }
        @{ Name = 'a list holding a list of empty values'; TenantFilter = @(, @('', ' ')) }
    ) {
        $Task = [pscustomobject]@{ Name = 'Fixture'; Command = 'Get-CIPPFixture'; Parameters = [pscustomobject]@{ Threshold = 5 } }
        if ($_.ContainsKey('TenantFilter')) { $Task | Add-Member -NotePropertyName 'TenantFilter' -NotePropertyValue $TenantFilter }

        $Result = Add-CIPPScheduledTask -Task $Task -RunNow

        $Result | Should -Be 'Error - Choose a tenant, a tenant group or All Tenants for this task.'
        $script:Persisted | Should -HaveCount 0
        Should -Invoke -CommandName Add-CippQueueMessage -Times 0
        Should -Invoke -CommandName Write-LogMessage -Times 1 -ParameterFilter { $Sev -eq 'Warning' -and $message -match 'no tenant' }
    }

    It 'stores a task for <Name>' -ForEach @(
        @{ Name = 'a tenant domain'; TenantFilter = 'contoso.onmicrosoft.com'; Stored = 'contoso.onmicrosoft.com' }
        @{ Name = 'a tenant id'; TenantFilter = '11111111-1111-1111-1111-111111111111'; Stored = '11111111-1111-1111-1111-111111111111' }
        @{ Name = 'a tenant selector'; TenantFilter = [pscustomobject]@{ value = 'contoso.onmicrosoft.com'; label = 'Contoso'; type = 'Tenant' }; Stored = 'contoso.onmicrosoft.com' }
        @{ Name = 'All Tenants'; TenantFilter = 'AllTenants'; Stored = 'AllTenants' }
        @{ Name = 'a tenant group'; TenantFilter = [pscustomobject]@{ value = 'group-1'; label = 'Group 1'; type = 'Group' }; Stored = 'group-1' }
        @{ Name = 'the No tenant placeholder'; TenantFilter = 'No tenant'; Stored = 'No tenant' }
        @{ Name = 'the PartnerTenant placeholder'; TenantFilter = 'PartnerTenant'; Stored = 'PartnerTenant' }
    ) {
        $Result = Add-CIPPScheduledTask -Task ([pscustomobject]@{ Name = 'Fixture'; Command = 'Get-CIPPFixture'; TenantFilter = $TenantFilter; Parameters = [pscustomobject]@{ Threshold = 5 } })

        $Result | Should -BeLike 'Successfully added task: Fixture.*'
        $script:Persisted | Should -HaveCount 1
        $script:Persisted[0].Tenant | Should -Be $Stored
    }

    It 'runs a stored task now by its RowKey with no tenant in the call' {
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Name = 'Fixture'; Tenant = 'contoso.onmicrosoft.com'; Recurrence = '0'; ScheduledTime = '0'; TaskState = 'Completed' } }

        $Result = Add-CIPPScheduledTask -RunNow -RowKey 'task-1'

        $Result | Should -Be 'Task Fixture scheduled to run now'
        Should -Invoke -CommandName Add-CippQueueMessage -Times 1
    }
}
