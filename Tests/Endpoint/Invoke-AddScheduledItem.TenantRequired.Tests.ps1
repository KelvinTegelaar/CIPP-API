# Run Now on a stored task answers 400 when the task names no tenant, and nothing is queued.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) $script:ExistingTask }
    function Update-AzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Add-CIPPScheduledTask { param($Task, $Headers, $Hidden, $DisallowDuplicateName, $DesiredStartTime, $RowKey, [switch]$RunNow) 'queued' }
    function Test-CippTenantInScope { param($Tenant) $true }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Scheduler/Invoke-AddScheduledItem.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Send-RunNow {
        Invoke-AddScheduledItem -Request ([pscustomobject]@{ Headers = @{}; Query = @{}; Body = [pscustomobject]@{ RowKey = 'task-1'; RunNow = $true } })
    }
}

Describe 'Invoke-AddScheduledItem Run Now requires a tenant on the task' {
    BeforeEach {
        Mock Update-AzDataTableEntity {}
        Mock Add-CIPPScheduledTask { 'queued' }
    }

    It 'answers 400 for a task whose tenant is <Name>' -ForEach @(
        @{ Name = 'missing'; Row = @{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1' } }
        @{ Name = 'empty'; Row = @{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Tenant = '' } }
        @{ Name = 'spaces'; Row = @{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Tenant = '   ' } }
    ) {
        $script:ExistingTask = [pscustomobject]$Row

        $Response = Send-RunNow

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -Be 'This task has no tenant, so it cannot run. Edit the task and choose a tenant, a tenant group or All Tenants.'
        Should -Invoke Add-CIPPScheduledTask -Times 0
        Should -Invoke Update-AzDataTableEntity -Times 0
    }

    It 'queues a task whose tenant is <Tenant>' -ForEach @(
        @{ Tenant = 'contoso.onmicrosoft.com' }
        @{ Tenant = 'AllTenants' }
        @{ Tenant = 'No tenant' }
        @{ Tenant = 'PartnerTenant' }
    ) {
        $script:ExistingTask = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Tenant = $Tenant }

        $Response = Send-RunNow

        $Response.StatusCode | Should -Be 200
        Should -Invoke Add-CIPPScheduledTask -Times 1 -ParameterFilter { $RowKey -eq 'task-1' -and $RunNow }
    }
}
