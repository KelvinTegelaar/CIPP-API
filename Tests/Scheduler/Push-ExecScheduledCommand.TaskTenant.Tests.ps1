# Pester tests for the tenant a scheduled task for one customer tenant keeps its requests on.
#
# A command can take its tenant from inside a parameter object (Item.TenantFilter, UserObj.tenantFilter). When that
# value is missing or empty the Graph helpers fall back to the partner tenant. While the command of a task for one
# customer tenant runs, Get-AuthorisedRequest now requires that tenant; nothing else is narrowed.
# The executor, the context setter, Get-Tenants, the authorisation check and the Graph helpers are the real ones;
# tables, the token and the HTTP call are stubs that record what was asked.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Core = Join-Path $RepoRoot 'Modules/CIPPCore/Public'
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Push-ExecScheduledCommand.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    $script:SavedTenantId = $env:TenantID
    $env:TenantID = '99999999-9999-9999-9999-999999999999'

    . (Join-Path $Core 'Get-CIPPScheduledTaskNextRun.ps1')
    function Set-CippUserAgentContext { param($Headers, $Source, $TaskId) }
    function Get-CippTable { param($tablename) }
    function Get-AzDataTableEntity { param($Context, $Filter, $Property) }
    function Update-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function Write-LogMessage { param($headers, $API, $message, $sev, $tenant, $tenantid, $LogData) }
    function Send-CIPPScheduledTaskAlert { param($Results, $TaskInfo, $TenantFilter, $TaskType, $Attachments) }
    function Get-CippException { param($Exception) @{ NormalizedError = $Exception.Exception.Message } }
    function Get-DeltaQueryUrl { param($TenantFilter, $PartitionKey) }
    function New-GraphDeltaQuery { param($DeltaUrl, $TenantFilter, $PartitionKey) }
    function Test-DeltaQueryConditions { param($Query, $Trigger, $TenantFilter, $LastTrigger) }

    $script:Seen = @{}
    $null = New-Module -Name CIPPCore -ArgumentList $Core, $script:Seen -ScriptBlock {
        param($Core, $Seen)
        $script:TenantRows = foreach ($Row in @(
                @{ Id = '11111111-1111-1111-1111-111111111111'; Domain = 'tenanta.onmicrosoft.com' }
                @{ Id = '22222222-2222-2222-2222-222222222222'; Domain = 'tenantb.onmicrosoft.com' }
                @{ Id = '99999999-9999-9999-9999-999999999999'; Domain = 'partner.onmicrosoft.com' }
                @{ Id = '88888888-8888-8888-8888-888888888888'; Domain = 'partner2.onmicrosoft.com'; Partner = $true }
                @{ Id = '33333333-3333-3333-3333-333333333333'; Domain = 'tenantc.onmicrosoft.com'; Excluded = $true }
            )) {
            [pscustomobject]@{ PartitionKey = 'Tenants'; RowKey = $Row.Id; customerId = $Row.Id; defaultDomainName = $Row.Domain; initialDomainName = $Row.Domain; displayName = $Row.Domain; Excluded = [bool]$Row.Excluded; isPartnerTenantRow = [bool]$Row.Partner }
        }
        function Get-CippTable { param($tablename) @{ Context = $tablename } }
        function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property) if ($Context -eq 'Tenants') { $script:TenantRows.Where({ $Filter -notmatch 'Excluded eq false' -or -not $_.Excluded }) } }
        function Get-CIPPFeatureFlag { @{ Enabled = $true } }
        function Write-LogMessage { }
        function Assert-CIPPMicrosoftHost { param($Uri) }
        function Get-CippUserAgent { 'test' }
        function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
        function Get-GraphToken { param($tenantid, $scope, $AsApp, $SkipCache, [switch]$UseCertificate) $Seen.Tokens.Add([string]$tenantid); @{ Authorization = 'Bearer stub' } }
        function Invoke-CIPPRestMethod { param($Uri, $Method, $Headers, $ContentType, $Body, $ResponseHeadersVariable, [switch]$SkipHttpErrorCheck) $Seen.Requests.Add("$Method $Uri"); [pscustomobject]@{ id = 'stub' } }
        . (Join-Path $Core 'ConvertTo-CIPPODataFilterValue.ps1')
        . (Join-Path $Core 'GraphHelper/Get-Tenants.ps1')
        . (Join-Path $Core 'GraphHelper/Get-AuthorisedRequest.ps1')
        . (Join-Path $Core 'GraphHelper/Get-AuthorisedRequestError.ps1')
        . (Join-Path $Core 'GraphHelper/New-GraphGetRequest.ps1')
        . (Join-Path $Core 'GraphHelper/New-GraphPOSTRequest.ps1')
        . (Join-Path $Core 'Set-CippScheduledTaskContext.ps1')
        . (Join-Path $Core 'Authentication/Initialize-CippRequestContext.ps1')

        # Commands that read their tenant the way Push-ListGraphRequestQueue, New-CIPPUser and Set-CIPPUser do.
        function Get-CIPPItemUsers {
            [CmdletBinding()]
            param($Item)
            New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/users' -tenantid $Item.TenantFilter
        }
        function Set-CIPPUserObjUser {
            [CmdletBinding()]
            param($UserObj)
            New-GraphPOSTRequest -uri 'https://graph.microsoft.com/beta/users' -tenantid $UserObj.tenantFilter -type POST -body '{}'
        }
        function Send-CIPPItemRequest {
            [CmdletBinding()]
            param($Item)
            if ($Item.Type) {
                New-GraphPOSTRequest -uri $Item.Uri -tenantid $Item.Organisation -type $Item.Type -body '{}' -NoAuthCheck ([bool]$Item.NoAuthCheck)
            } else {
                New-GraphGetRequest -uri $Item.Uri -tenantid $Item.Organisation
            }
        }
        function Get-CIPPVisibleTenants {
            [CmdletBinding()]
            param($Fail)
            $Seen.TaskTenant = $script:CippScheduledTaskTenantStorage.Value
            $Seen.Visible = @((Get-Tenants).customerId)
            if ($Fail) { throw 'command failure' }
            'ok'
        }
        function Get-CIPPTestState { @{ TaskTenant = $script:CippScheduledTaskTenantStorage.Value; AllowedTenants = $script:CippAllowedTenantsStorage.Value; VariableMemo = $script:CIPPVariableMemo } }
        function Set-CIPPTestState { param($AllowedTenants) Initialize-CippRequestContext; $script:CippAllowedTenantsStorage.Value = $AllowedTenants; $script:CIPPVariableMemo = @{ Tenants = @{} } }
        Export-ModuleMember -Function Get-Tenants, Set-CippScheduledTaskContext, Initialize-CippRequestContext, New-GraphGetRequest, Get-CIPPItemUsers, Set-CIPPUserObjUser, Send-CIPPItemRequest, Get-CIPPVisibleTenants, Get-CIPPTestState, Set-CIPPTestState
    } | Import-Module -Force -PassThru

    . $FunctionPath

    function Invoke-Task {
        param([string]$Parameters = '{}', [string]$Command = 'Get-CIPPItemUsers', [string]$Tenant = 'tenanta.onmicrosoft.com', [string]$TenantGroup, [string]$Trigger)
        $TaskInfo = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Name = 'Task tenant task'; Tenant = $Tenant; TenantGroup = $TenantGroup; Recurrence = '0'; ScheduledTime = '1000' }
        if ($Trigger) { $TaskInfo | Add-Member -NotePropertyName Trigger -NotePropertyValue $Trigger }
        Push-ExecScheduledCommand -Item ([pscustomobject]@{ Command = $Command; Parameters = $Parameters | ConvertFrom-Json -AsHashtable; TaskInfo = $TaskInfo })
    }
}

AfterAll {
    Remove-Module -Name CIPPCore -Force -ErrorAction SilentlyContinue
    $env:TenantID = $script:SavedTenantId
}

Describe 'Push-ExecScheduledCommand keeps the requests of a task for one customer tenant on that tenant' {
    BeforeEach {
        $script:Seen.Tokens = [System.Collections.Generic.List[string]]::new()
        $script:Seen.Requests = [System.Collections.Generic.List[string]]::new()
        $script:Seen.TaskTenant = 'not run'
        $script:Seen.Visible = $null
        $script:Writes = [System.Collections.Generic.List[object]]::new()
        Set-CippScheduledTaskContext -TaskId $null
        Set-CIPPTestState
        Mock Get-CippTable { @{ Context = 'stub' } }
        Mock Get-AzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; TaskState = 'Pending' } }
        Mock Update-AzDataTableEntity { $script:Writes.Add($Entity) }
        Mock Get-DeltaQueryUrl { 'https://graph.example/delta' }
        Mock New-GraphDeltaQuery { @{ value = @() } }
        Mock Test-DeltaQueryConditions { @{ ConditionsMet = $true; MatchedData = @(@{ id = 'one' }, @{ id = 'two' }) } }
    }

    Context 'A request for no tenant or for another tenant' {
        It 'fails the task before any request when <Name>' -ForEach @(
            @{ Name = 'Item has no tenant key'; Command = 'Get-CIPPItemUsers'; Parameters = '{"Item":{"Endpoint":"users"}}' }
            @{ Name = 'Item.TenantFilter is empty'; Command = 'Get-CIPPItemUsers'; Parameters = '{"Item":{"TenantFilter":"","Endpoint":"users"}}' }
            @{ Name = 'Item.TenantFilter is null'; Command = 'Get-CIPPItemUsers'; Parameters = '{"Item":{"TenantFilter":null,"Endpoint":"users"}}' }
            @{ Name = 'UserObj has no tenant key'; Command = 'Set-CIPPUserObjUser'; Parameters = '{"UserObj":{"username":"new.user"}}' }
            @{ Name = 'UserObj.tenantFilter is empty'; Command = 'Set-CIPPUserObjUser'; Parameters = '{"UserObj":{"tenantFilter":"","username":"new.user"}}' }
            @{ Name = 'UserObj.tenantFilter is null'; Command = 'Set-CIPPUserObjUser'; Parameters = '{"UserObj":{"tenantFilter":null,"username":"new.user"}}' }
            @{ Name = 'a field the scheduler does not set names another tenant by domain'; Command = 'Send-CIPPItemRequest'; Parameters = '{"Item":{"Uri":"https://graph.microsoft.com/beta/users","Organisation":"tenantb.onmicrosoft.com"}}' }
            @{ Name = 'a field the scheduler does not set names another tenant by id'; Command = 'Send-CIPPItemRequest'; Parameters = '{"Item":{"Uri":"https://graph.microsoft.com/beta/users","Organisation":"22222222-2222-2222-2222-222222222222"}}' }
            @{ Name = 'a field the scheduler does not set names the partner tenant by id'; Command = 'Send-CIPPItemRequest'; Parameters = '{"Item":{"Uri":"https://graph.microsoft.com/beta/users","Organisation":"99999999-9999-9999-9999-999999999999"}}' }
            @{ Name = 'a partner-level address is read for another tenant'; Command = 'Send-CIPPItemRequest'; Parameters = '{"Item":{"Uri":"https://graph.microsoft.com/beta/organization","Organisation":"tenantb.onmicrosoft.com"}}' }
            @{ Name = 'a partner-level address is read for no tenant'; Command = 'Send-CIPPItemRequest'; Parameters = '{"Item":{"Uri":"https://graph.microsoft.com/beta/contracts"}}' }
            @{ Name = 'Partner Center is read for another customer'; Command = 'Send-CIPPItemRequest'; Parameters = '{"Item":{"Uri":"https://api.partnercenter.microsoft.com/v1/customers/22222222-2222-2222-2222-222222222222/subscriptions"}}' }
        ) {
            $Result = Invoke-Task -Command $Command -Parameters $Parameters

            $Result | Should -Be 'Task Failed.'
            $script:Writes[-1].TaskState | Should -Be 'Failed'
            $script:Writes[-1].Results | Should -BeLike '*request denied: this task runs for one tenant*'
            $script:Seen.Tokens | Should -HaveCount 0
            $script:Seen.Requests | Should -HaveCount 0
        }

        It 'fails the task before any request when no partner tenant id is configured' {
            $env:TenantID = $null
            try { $Result = Invoke-Task -Parameters '{"Item":{"Endpoint":"users"}}' } finally { $env:TenantID = '99999999-9999-9999-9999-999999999999' }

            $Result | Should -Be 'Task Failed.'
            $script:Seen.Tokens | Should -HaveCount 0
        }

        It 'fails a Partner Center read for another customer when an earlier request left its tenant scope behind' {
            Set-CIPPTestState -AllowedTenants @('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222')

            $Result = Invoke-Task -Command 'Send-CIPPItemRequest' -Parameters '{"Item":{"Uri":"https://api.partnercenter.microsoft.com/v1/customers/22222222-2222-2222-2222-222222222222/subscriptions"}}'

            $Result | Should -Be 'Task Failed.'
            $script:Seen.Tokens | Should -HaveCount 0
        }

        It 'fails the task before any request when its tenant has been excluded since' {
            $Result = Invoke-Task -Tenant 'tenantc.onmicrosoft.com' -Parameters '{"Item":{"Endpoint":"users"}}'

            $Result | Should -Be 'Task Failed.'
            $script:Writes[-1].Results | Should -BeLike '*request denied: this task runs for one tenant*'
            $script:Seen.Tokens | Should -HaveCount 0
        }

        It 'fails a member run of a tenant group task the same way' {
            $Result = Invoke-Task -Tenant 'group-1' -TenantGroup '{"value":"group-1"}' -Parameters '{"TenantFilter":"tenanta.onmicrosoft.com","Item":{"Endpoint":"users"}}'

            $Result | Should -Be 'Task Failed.'
            $script:Seen.Tokens | Should -HaveCount 0
        }

        It 'fails a task that names a tenant <Name> was allowed to reach' -ForEach @(
            @{ Name = 'the task before it'; Organisation = 'tenantb.onmicrosoft.com' }
            @{ Name = 'a request outside a task'; Organisation = '22222222-2222-2222-2222-222222222222' }
        ) {
            Invoke-Task -Tenant 'tenantb.onmicrosoft.com' -Parameters '{"Item":{"TenantFilter":"tenantb.onmicrosoft.com"}}' | Should -Be 'Task Completed Successfully.'
            if ($Name -eq 'a request outside a task') { $null = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/users' -tenantid $Organisation }
            $script:Seen.Tokens.Clear()

            Invoke-Task -Command 'Send-CIPPItemRequest' -Parameters (@{ Item = @{ Uri = 'https://graph.microsoft.com/beta/users'; Organisation = $Organisation } } | ConvertTo-Json) | Should -Be 'Task Failed.'
            $script:Seen.Tokens | Should -HaveCount 0
        }
    }

    Context 'Requests that run as before' {
        It 'runs a task whose command <Name>' -ForEach @(
            @{ Name = 'names its own tenant by domain'; Item = @{ Uri = 'https://graph.microsoft.com/beta/users'; Organisation = 'tenanta.onmicrosoft.com' }; Token = 'tenanta.onmicrosoft.com' }
            @{ Name = 'names its own tenant by id'; Item = @{ Uri = 'https://graph.microsoft.com/beta/users'; Organisation = '11111111-1111-1111-1111-111111111111' }; Token = '11111111-1111-1111-1111-111111111111' }
            @{ Name = 'reads a partner-level address for its own tenant'; Item = @{ Uri = 'https://graph.microsoft.com/beta/organization'; Organisation = 'tenanta.onmicrosoft.com' }; Token = 'tenanta.onmicrosoft.com' }
            @{ Name = 'reads Lighthouse with no tenant'; Item = @{ Uri = 'https://graph.microsoft.com/beta/tenantRelationships/managedTenants/windowsProtectionStates' }; Token = '' }
            @{ Name = 'reads Partner Center for its own customer'; Item = @{ Uri = 'https://api.partnercenter.microsoft.com/v1/customers/11111111-1111-1111-1111-111111111111/subscriptions' }; Token = '' }
            @{ Name = 'sends mail as the CIPP account without the tenant check'; Item = @{ Uri = 'https://graph.microsoft.com/v1.0/me/sendMail'; Organisation = '99999999-9999-9999-9999-999999999999'; Type = 'POST'; NoAuthCheck = $true }; Token = '99999999-9999-9999-9999-999999999999' }
        ) {
            $Result = Invoke-Task -Command 'Send-CIPPItemRequest' -Parameters (@{ Item = $Item } | ConvertTo-Json)

            $Result | Should -Be 'Task Completed Successfully.'
            $script:Writes[-1].TaskState | Should -Be 'Completed'
            $script:Seen.Tokens | Should -Be @($Token)
            $script:Seen.Requests | Should -HaveCount 1
        }

        It 'leaves <Name> as it was' -ForEach @(
            @{ Name = 'an All Tenants member run'; Tenant = 'AllTenants'; Parameters = '{"TenantFilter":"tenanta.onmicrosoft.com","Item":{"Endpoint":"users"}}' }
            @{ Name = 'a task for the partner tenant'; Tenant = '99999999-9999-9999-9999-999999999999'; Parameters = '{"Item":{"Endpoint":"users"}}' }
            @{ Name = 'a task for another partner tenant'; Tenant = 'partner2.onmicrosoft.com'; Parameters = '{"Item":{"Endpoint":"users"}}' }
            @{ Name = 'a PartnerTenant task'; Tenant = 'PartnerTenant'; Parameters = '{"Item":{"Endpoint":"users"}}' }
            @{ Name = 'a No tenant task'; Tenant = 'No tenant'; Parameters = '{"Item":{"Endpoint":"users"}}' }
        ) {
            $null = Invoke-Task -Tenant $Tenant -Parameters $Parameters
            $script:Seen.Tokens | Should -Be @('')
            $script:Seen.Requests | Should -HaveCount 1

            $null = Invoke-Task -Tenant $Tenant -Command 'Get-CIPPVisibleTenants' -Parameters ($Parameters -replace ',?"Item":\{[^}]*\}')
            $script:Seen.TaskTenant | Should -BeNullOrEmpty
            $script:Seen.Visible | Should -HaveCount 4
        }

        It 'allows a request for another tenant again once the task has ended' {
            Invoke-Task -Parameters '{"Item":{"TenantFilter":"tenanta.onmicrosoft.com"}}' | Should -Be 'Task Completed Successfully.'

            $null = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/users' -tenantid 'tenantb.onmicrosoft.com'
            $null = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/users'

            $script:Seen.Tokens | Should -Be @('tenanta.onmicrosoft.com', 'tenantb.onmicrosoft.com', '')
        }
    }

    Context 'The task tenant lasts only while the command runs and narrows nothing else' {
        It 'is set inside the command, leaves the tenant list whole and is gone after it returns' {
            $null = Invoke-Task -Command 'Get-CIPPVisibleTenants'

            $script:Seen.TaskTenant | Should -Be '11111111-1111-1111-1111-111111111111'
            $script:Seen.Visible | Should -HaveCount 4
            $State = Get-CIPPTestState
            $State.TaskTenant | Should -BeNullOrEmpty
            $State.AllowedTenants | Should -BeNullOrEmpty
            $State.VariableMemo | Should -Not -BeNullOrEmpty
        }

        It 'is gone after the command throws' {
            Invoke-Task -Command 'Get-CIPPVisibleTenants' -Parameters '{"Fail":true}' | Should -Be 'Task Failed.'

            $script:Seen.TaskTenant | Should -Be '11111111-1111-1111-1111-111111111111'
            (Get-CIPPTestState).TaskTenant | Should -BeNullOrEmpty
        }

        It 'is set for a task that runs once per matched resource and gone after it' {
            $null = Invoke-Task -Command 'Get-CIPPVisibleTenants' -Trigger '{"Type":"DeltaQuery","ExecutePerResource":true}'

            $script:Seen.TaskTenant | Should -Be '11111111-1111-1111-1111-111111111111'
            (Get-CIPPTestState).TaskTenant | Should -BeNullOrEmpty
        }

        It 'is cleared when a request starts' {
            Set-CippScheduledTaskContext -TaskId 'earlier' -TaskTenant '22222222-2222-2222-2222-222222222222'

            Initialize-CippRequestContext

            (Get-CIPPTestState).TaskTenant | Should -BeNullOrEmpty
        }

        It 'is cleared when the next run starts' {
            Set-CippScheduledTaskContext -TaskId 'earlier' -TaskTenant '22222222-2222-2222-2222-222222222222'
            Mock Get-AzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; TaskState = 'Completed' } }

            $null = Invoke-Task -Command 'Get-CIPPVisibleTenants'

            $script:Seen.TaskTenant | Should -Be 'not run'
            (Get-CIPPTestState).TaskTenant | Should -BeNullOrEmpty
        }
    }
}
