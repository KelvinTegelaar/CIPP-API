# Who may save a template library task through AddScheduledItem, and which repository it may name.
#
# The access decision is the real one (Test-CIPPAccess, Assert-CippTenantAccess); a caller is sent through the
# dispatcher's check first, as a request is. Only storage, the API-client lookup and the save itself are stubbed.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication'
    $PrivateAuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Private/Authentication'

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) $script:Tenants }
    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter, $Property) if ($TableName -eq 'CommunityRepos') { $script:StoredRepos } else { $script:StoredTask } }
    function Update-AzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Add-CIPPScheduledTask { param($Task, $Headers, $Hidden, $DisallowDuplicateName, $DesiredStartTime, $RowKey, [switch]$RunNow) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev) }
    function Get-CIPPSchedulerBlockedCommands { }
    function Test-CippTenantInScope { param($Tenant) $true }
    function Get-CippApiClient { param($AppId) }
    function Test-IpInRange { param($IPAddress, $Range) $false }
    function Get-CIPPRolePermissions { param($RoleName) }
    New-Module -Name CIPPCore -ScriptBlock {
        function New-CIPPTemplateRun { param($TemplateSettings, $TenantFilter) }
        function Get-CIPPTextReplacement { param($TenantFilter, $Text) }
    } | Import-Module

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Resolve-CIPPCommand.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPCommunityRepo.ps1')
    . (Join-Path $AuthDir 'Test-CippRoleTenantScope.ps1')
    . (Join-Path $AuthDir 'Expand-CippScopeTenantItem.ps1')
    . (Join-Path $AuthDir 'Assert-CippTenantAccess.ps1')
    . (Join-Path $AuthDir 'Test-CIPPAccess.ps1')
    . (Join-Path $PrivateAuthDir 'Get-CippRequestIPAddress.ps1')
    . (Join-Path $PrivateAuthDir 'Find-CippBaseRole.ps1')
    $Endpoint = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Scheduler/Invoke-AddScheduledItem.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Endpoint -Raw)))

    $script:SavedRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    $script:CIPPFunctionPermissions = @{
        'Invoke-AddScheduledItem' = @{ Role = 'CIPP.Scheduler.ReadWrite'; Functionality = 'Entrypoint' }
    }
    $script:CIPPBaseRoles = Get-Content (Join-Path $RepoRoot 'Config/cipp-roles.json') -Raw | ConvertFrom-Json

    $script:Tenants = @(
        [pscustomobject]@{ customerId = 't-a'; defaultDomainName = 'a.example' }
        [pscustomobject]@{ customerId = 't-b'; defaultDomainName = 'b.example' }
    )
    $Scheduler = @('CIPP.Core.Read', 'CIPP.Scheduler.Read', 'CIPP.Scheduler.ReadWrite')
    $Library = @('CIPP.Core.Read', 'CIPP.TemplateLibrary.Read', 'CIPP.TemplateLibrary.ReadWrite')
    $LibraryRead = @('CIPP.Core.Read', 'CIPP.TemplateLibrary.Read')
    $script:Roles = @{
        'scheduler-a'   = @{ Permissions = $Scheduler; AllowedTenants = @('t-a') }
        'scheduler-all' = @{ Permissions = $Scheduler; AllowedTenants = @('AllTenants') }
        'library-a'     = @{ Permissions = $Library; AllowedTenants = @('t-a') }
        'library-b'     = @{ Permissions = $Library; AllowedTenants = @('t-b') }
        'library-all'   = @{ Permissions = $Library; AllowedTenants = @('AllTenants') }
        'library-all-no-saves' = @{ Permissions = $Library; AllowedTenants = @('AllTenants'); BlockedEndpoints = @('AddScheduledItem') }
        'library-read-a' = @{ Permissions = $LibraryRead; AllowedTenants = @('t-a') }
    }

    # What frontend/src/pages/tools/templatelib/index.jsx posts for a repository and for a tenant.
    function New-RepositoryLibrary {
        param($FullName = 'CyberDrain/CIPP-Templates', $TenantFilter = 'No tenant')
        @{
            TenantFilter  = $TenantFilter
            Name          = "CIPP Template $FullName"
            Command       = @{ value = 'New-CIPPTemplateRun' }
            Parameters    = @{ TemplateSettings = @{
                    ca = $false; intuneconfig = $false; intunecompliance = $false; intuneprotection = $false
                    templateRepo       = @{ label = "Templates (https://github.com/$FullName)"; value = $FullName; addedFields = @{ branch = 'main' } }
                    templateRepoBranch = @{ label = 'main'; value = 'main' }
                    standardsconfig = $true; groupTemplates = $true; policyTemplates = $true; caTemplates = $true
                }
            }
            ScheduledTime = 1765238355
            Recurrence    = @{ value = '7d' }
        }
    }
    function New-TenantLibrary {
        param($Tenant = 'a.example')
        @{
            TenantFilter  = $Tenant
            Name          = "CIPP Template $Tenant"
            Command       = @{ value = 'New-CIPPTemplateRun' }
            Parameters    = @{ TemplateSettings = @{ ca = $true; intuneconfig = $true; intunecompliance = $false; intuneprotection = $false; tenantFilter = @{ value = $Tenant; label = $Tenant } } }
            ScheduledTime = 1765238355
            Recurrence    = @{ value = '4h' }
        }
    }

    function Send-AddScheduledItem {
        param([string[]]$Role, $Body)
        $script:CallerRoles = @($Role)
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'AddScheduledItem' }
            Headers = @{
                'x-ms-client-principal-idp'  = 'aad'
                'x-ms-client-principal-name' = '11111111-1111-1111-1111-111111111111'
                'x-forwarded-for'            = '1.2.3.4'
            }
            Query   = @{ DisallowDuplicateName = 'true' }
            Body    = $Body | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        }
        try { $null = Test-CIPPAccess -Request $Request } catch { return [pscustomobject]@{ StatusCode = 'refused by the endpoint permission'; Body = @{ Results = $_.Exception.Message } } }
        Invoke-AddScheduledItem -Request $Request -TriggerMetadata $null
    }
}

AfterAll {
    $env:CIPPRootPath = $script:SavedRootPath
    Remove-Module -Name CIPPCore -ErrorAction SilentlyContinue
}

Describe 'Invoke-AddScheduledItem template library task' {
    BeforeEach {
        # The second row is what a failed Add leaves behind: no key and no name.
        $script:StoredRepos = @(
            [pscustomobject]@{ PartitionKey = 'CommunityRepos'; RowKey = '42'; FullName = 'Contoso/Our-Templates' }
            [pscustomobject]@{ PartitionKey = 'CommunityRepos'; RowKey = ''; FullName = '' }
        )
        $script:StoredTask = $null

        Mock Write-LogMessage { }
        Mock Add-CIPPScheduledTask { 'Successfully added task' }
        Mock Get-CippApiClient { [pscustomobject]@{ AppName = 'TestApp'; Role = $script:CallerRoles; IPRange = @('Any') } }
        Mock Get-CIPPRolePermissions {
            if (-not $script:Roles.ContainsKey($RoleName)) { throw "Role $RoleName not found." }
            $Definition = $script:Roles[$RoleName]
            [pscustomobject]@{ Role = $RoleName; Permissions = $Definition.Permissions; AllowedTenants = $Definition.AllowedTenants; BlockedTenants = @(); BlockedEndpoints = @($Definition.BlockedEndpoints) }
        }
    }

    Context 'the template library permission' {
        It 'refuses a repository library from a caller who holds only the scheduler permission' {
            $Body = New-RepositoryLibrary -FullName 'someone/their-templates' -TenantFilter @{ value = 'a.example'; label = 'A' }
            $Body.ScheduledTime = 0
            $Body.Recurrence = @{ value = '0'; label = 'Once' }

            $Response = Send-AddScheduledItem -Role 'scheduler-a' -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match 'Template Library permission'
            $Response.Body.Results | Should -Match 'CIPP\.TemplateLibrary\.ReadWrite'
            Should -Invoke Add-CIPPScheduledTask -Times 0 -Exactly
        }

        It 'refuses a tenant library from a caller who holds only the scheduler permission' {
            $Response = Send-AddScheduledItem -Role 'scheduler-a' -Body (New-TenantLibrary)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Add-CIPPScheduledTask -Times 0 -Exactly
        }

        It 'refuses a caller whose template library permission is read only' {
            $Response = Send-AddScheduledItem -Role 'scheduler-a', 'library-read-a' -Body (New-TenantLibrary)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Add-CIPPScheduledTask -Times 0 -Exactly
        }

        It 'refuses when the role that holds the permission does not cover the tenant' {
            $Response = Send-AddScheduledItem -Role 'scheduler-a', 'library-b' -Body (New-TenantLibrary)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match 'a\.example'
            Should -Invoke Add-CIPPScheduledTask -Times 0 -Exactly
        }

        It 'refuses when a role that holds the permission blocks the endpoint' {
            $Response = Send-AddScheduledItem -Role 'scheduler-all', 'library-all-no-saves' -Body (New-RepositoryLibrary)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Add-CIPPScheduledTask -Times 0 -Exactly
        }

        It 'holds a differently cased command name to the same rule' {
            $Body = New-TenantLibrary
            $Body.Command = 'new-cipptemplaterun'

            $Response = Send-AddScheduledItem -Role 'scheduler-a' -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Add-CIPPScheduledTask -Times 0 -Exactly
        }

        It 'saves the page''s tenant library for roles that hold both permissions on that tenant' {
            $Response = Send-AddScheduledItem -Role 'scheduler-a', 'library-a' -Body (New-TenantLibrary)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly -ParameterFilter { $Task.Command.value -eq 'New-CIPPTemplateRun' -and $Task.TenantFilter -eq 'a.example' -and $DisallowDuplicateName -eq 'true' }
        }

        It 'saves the page''s repository library for <Caller>' -ForEach @(
            @{ Caller = 'the built-in editor'; Role = @('editor') }
            @{ Caller = 'custom roles that hold both permissions for all tenants'; Role = @('scheduler-all', 'library-all') }
        ) {
            $Response = Send-AddScheduledItem -Role $Role -Body (New-RepositoryLibrary)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            $Response.Body.Results | Should -Be 'Successfully added task'
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly -ParameterFilter {
                $Task.TenantFilter -eq 'No tenant' -and $Task.Parameters.TemplateSettings.templateRepo.value -eq 'CyberDrain/CIPP-Templates' -and
                $Task.Parameters.TemplateSettings.templateRepoBranch.value -eq 'main' -and $Task.Recurrence.value -eq '7d'
            }
        }
    }

    Context 'the repository a library names' {
        It 'refuses <Case>' -ForEach @(
            @{ Case = 'a repository that is not registered'; Repo = @{ value = 'someone/their-templates'; label = 'x' } }
            @{ Case = 'a repository with no name'; Repo = @{ label = 'x' } }
            @{ Case = 'a repository given as plain text'; Repo = 'CyberDrain/CIPP-Templates' }
            @{ Case = 'a list of two repositories'; Repo = @(@{ value = 'CyberDrain/CIPP-Templates'; label = 'x' }, @{ value = 'j0eyv/ConditionalAccessBaseline'; label = 'y' }) }
        ) {
            $Body = New-RepositoryLibrary
            $Body.Parameters.TemplateSettings.templateRepo = $Repo

            $Response = Send-AddScheduledItem -Role 'editor' -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
            $Response.Body.Results | Should -Match 'Catalog page'
            Should -Invoke Add-CIPPScheduledTask -Times 0 -Exactly
        }

        It 'saves a library for <Case>' -ForEach @(
            @{ Case = 'a repository added on the Catalog page'; FullName = 'Contoso/Our-Templates' }
            @{ Case = 'a repository whose name is cased differently'; FullName = 'contoso/our-templates' }
            @{ Case = 'a built-in repository'; FullName = 'j0eyv/ConditionalAccessBaseline' }
        ) {
            $Response = Send-AddScheduledItem -Role 'editor' -Body (New-RepositoryLibrary -FullName $FullName)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly
        }

        It 'saves a built-in repository before the repository table holds any row' {
            $script:StoredRepos = $null

            $Response = Send-AddScheduledItem -Role 'editor' -Body (New-RepositoryLibrary)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        }
    }

    Context 'everything else stays as it was' {
        It 'saves another command for a caller who holds only the scheduler permission' {
            $Body = @{ TenantFilter = 'a.example'; Name = 'Variables'; Command = @{ value = 'Get-CIPPTextReplacement' }; Parameters = @{ Text = '%tenantname%' }; ScheduledTime = 0; Recurrence = @{ value = '0' } }

            $Response = Send-AddScheduledItem -Role 'scheduler-a' -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly
        }

        It 'runs a stored library task now without asking again' {
            $script:StoredTask = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'row-1'; Tenant = 'a.example'; Command = 'New-CIPPTemplateRun' }

            $Response = Send-AddScheduledItem -Role 'scheduler-a' -Body @{ RowKey = 'row-1'; RunNow = $true; TenantFilter = 'a.example' }

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly -ParameterFilter { $RunNow -and $RowKey -eq 'row-1' }
        }
    }
}
