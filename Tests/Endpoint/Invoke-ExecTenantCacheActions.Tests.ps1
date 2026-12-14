# Who may clear the cache (ExecClearCache) or refresh tenants (ExecTenantRefresh), and that ListTenants does neither.
#
# The access decision is the real one (Test-CIPPAccess, Assert-CippTenantAccess, Get-CippRequestAllowedPermissions,
# Get-CippAllowedPermissions); only storage, the API-client lookup and the actions themselves are mocked.

BeforeDiscovery {
    $Actions = @(
        @{ Action = 'a cache clear'; Endpoint = 'ExecClearCache'; Body = @{} }
        @{ Action = 'a refresh of all tenants'; Endpoint = 'ExecTenantRefresh'; Body = @{} }
        @{ Action = 'a refresh of one tenant'; Endpoint = 'ExecTenantRefresh'; Body = @{ tenantFilter = 'a.example' } }
    )
}

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication'
    $PrivateAuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Private/Authentication'
    $FunctionPaths = foreach ($Name in 'ListTenants', 'ExecClearCache', 'ExecTenantRefresh') {
        (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter "Invoke-$Name.ps1" -File)[0].FullName
    }

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors, [switch]$SkipDomains, [switch]$TriggerRefresh) }
    function Remove-CIPPCache { param($TenantsOnly) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) }
    function Test-CippAllTenantsBlocked { $false }
    function Get-CippApiClient { param($AppId) }
    function Test-IpInRange { param($IPAddress, $Range) $false }
    function Get-CIPPRolePermissions { param($RoleName) }
    function Get-CippAccessScopeVersion { 'v1' }
    function Get-CippHttpPermissions { }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $AuthDir 'Test-CippRoleTenantScope.ps1')
    . (Join-Path $AuthDir 'Expand-CippScopeTenantItem.ps1')
    . (Join-Path $AuthDir 'Get-CippAccessScopeRule.ps1')
    . (Join-Path $AuthDir 'Get-CippAllowedPermissions.ps1')
    . (Join-Path $AuthDir 'Get-CippRequestAllowedPermissions.ps1')
    . (Join-Path $AuthDir 'Assert-CippTenantAccess.ps1')
    . (Join-Path $AuthDir 'Test-CIPPAccess.ps1')
    . (Join-Path $PrivateAuthDir 'Get-CippRequestIPAddress.ps1')
    . (Join-Path $PrivateAuthDir 'Find-CippBaseRole.ps1')
    foreach ($Path in $FunctionPaths) { . $Path }

    $script:SavedRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    $script:CIPPFunctionPermissions = @{
        'Invoke-ListTenants'       = @{ Role = 'CIPP.Core.Read'; Functionality = 'Entrypoint,AnyTenant,TenantGroup' }
        'Invoke-ExecClearCache'    = @{ Role = 'CIPP.AppSettings.ReadWrite'; Functionality = 'Entrypoint,AnyTenant' }
        'Invoke-ExecTenantRefresh' = @{ Role = 'CIPP.AppSettings.ReadWrite'; Functionality = 'Entrypoint,AnyTenant' }
    }
    $script:CIPPBaseRoles = Get-Content (Join-Path $RepoRoot 'Config/cipp-roles.json') -Raw | ConvertFrom-Json

    $script:Tenants = @(
        [pscustomobject]@{ customerId = 't-a'; defaultDomainName = 'a.example'; initialDomainName = 'a.onmicrosoft.com'; displayName = 'A' }
        [pscustomobject]@{ customerId = 't-b'; defaultDomainName = 'b.example'; initialDomainName = 'b.onmicrosoft.com'; displayName = 'B' }
    )
    $Settings = @('CIPP.Core.Read', 'CIPP.AppSettings.ReadWrite')
    $script:Roles = @{
        'settings-all' = @{ Permissions = $Settings; AllowedTenants = @('AllTenants') }
        'settings-a'   = @{ Permissions = $Settings; AllowedTenants = @('t-a') }
        'helpdesk-all' = @{ Permissions = @('CIPP.Core.Read', 'Identity.User.ReadWrite'); AllowedTenants = @('AllTenants') }
        'settings-all-other-block' = @{ Permissions = $Settings; AllowedTenants = @('AllTenants'); BlockedEndpoints = @('ExecExcludeTenant') }
        'settings-all-refresh-block' = @{ Permissions = $Settings; AllowedTenants = @('AllTenants'); BlockedEndpoints = @('ExecTenantRefresh') }
    }

    function Invoke-EndpointAs {
        param([string[]]$Role, [string]$Endpoint = 'ListTenants', $Body = @{}, $Query = @{})
        $script:CallerRoles = @($Role)
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = $Endpoint }
            Headers = @{
                'x-ms-client-principal-idp'  = 'aad'
                'x-ms-client-principal-name' = '11111111-1111-1111-1111-111111111111'
                'x-forwarded-for'            = '1.2.3.4'
            }
            Query   = $Query
            Body    = $Body
        }
        & "Invoke-$Endpoint" -Request $Request -TriggerMetadata $null
    }
}

AfterAll {
    $env:CIPPRootPath = $script:SavedRootPath
}

Describe 'Cache clear and tenant refresh endpoints' {
    BeforeEach {
        $script:CippAccessScopeRuleCache = @{}

        Mock Write-LogMessage { }
        Mock Remove-CIPPCache { 'cleared' }
        Mock Start-CIPPOrchestrator { }
        Mock Get-CippHttpPermissions { @('CIPP.Core.Read', 'CIPP.AppSettings.Read', 'CIPP.AppSettings.ReadWrite', 'Identity.User.Read', 'Identity.User.ReadWrite') }
        Mock Get-CippApiClient { [pscustomobject]@{ AppName = 'TestApp'; Role = $script:CallerRoles; IPRange = @('Any') } }
        Mock Get-CIPPRolePermissions {
            if (-not $script:Roles.ContainsKey($RoleName)) { throw "Role $RoleName not found." }
            $Definition = $script:Roles[$RoleName]
            [pscustomobject]@{ Role = $RoleName; Permissions = $Definition.Permissions; AllowedTenants = $Definition.AllowedTenants; BlockedTenants = @(); BlockedEndpoints = @($Definition.BlockedEndpoints) }
        }
        Mock Get-Tenants {
            if ($TenantFilter) {
                $script:Tenants.Where({ $_.customerId -eq $TenantFilter -or $_.defaultDomainName -eq $TenantFilter })
            } else {
                $script:Tenants
            }
        }
    }

    Context 'a caller without the application settings permission (<Role>)' -ForEach @(@{ Role = 'readonly' }, @{ Role = 'helpdesk-all' }) {
        It 'refuses <Action>' -ForEach $Actions {
            $Response = Invoke-EndpointAs -Role $Role -Endpoint $Endpoint -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match 'CIPP\.AppSettings\.ReadWrite'
            Should -Invoke Remove-CIPPCache -Times 0 -Exactly
            Should -Invoke Start-CIPPOrchestrator -Times 0 -Exactly
            Should -Invoke Get-Tenants -Times 0 -Exactly -ParameterFilter { $TriggerRefresh }
        }
    }

    Context 'a caller with the application settings permission on one tenant' {
        It 'refuses <Action>' -ForEach $Actions[0, 1] {
            $Response = Invoke-EndpointAs -Role 'settings-a' -Endpoint $Endpoint -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match ($Endpoint -eq 'ExecClearCache' ? 'for all tenants\.$' : 'Pick a tenant instead')
            Should -Invoke Remove-CIPPCache -Times 0 -Exactly
            Should -Invoke Start-CIPPOrchestrator -Times 0 -Exactly
        }

        It 'refuses a refresh that names a blank tenant, as a refresh of all tenants' {
            $Response = Invoke-EndpointAs -Role 'settings-a' -Endpoint 'ExecTenantRefresh' -Body @{ tenantFilter = ' ' }

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Get-Tenants -Times 0 -Exactly -ParameterFilter { $TriggerRefresh }
            Should -Invoke Start-CIPPOrchestrator -Times 0 -Exactly
        }

        It 'refuses a refresh of a tenant outside its list' {
            $Response = Invoke-EndpointAs -Role 'settings-a' -Endpoint 'ExecTenantRefresh' -Body @{ tenantFilter = 'b.example' }

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Be "Your roles don't include b.example. Ask an admin to add it to one of your roles."
            Should -Invoke Get-Tenants -Times 0 -Exactly -ParameterFilter { $TriggerRefresh }
        }

        It 'refreshes a tenant inside its list' {
            $Response = Invoke-EndpointAs -Role 'settings-a' -Endpoint 'ExecTenantRefresh' -Body @{ tenantFilter = 'a.example' }

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            $Response.Body.Results | Should -Be 'Refreshed tenant A (a.example).'
            Should -Invoke Get-Tenants -Times 1 -Exactly -ParameterFilter { $TriggerRefresh -and $TenantFilter -eq 'a.example' }
        }
    }

    Context 'a caller with the application settings permission on one tenant and another role on all tenants' {
        It 'refuses <Action>' -ForEach $Actions[0, 1] {
            $Response = Invoke-EndpointAs -Role 'settings-a', 'helpdesk-all' -Endpoint $Endpoint -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Remove-CIPPCache -Times 0 -Exactly
            Should -Invoke Start-CIPPOrchestrator -Times 0 -Exactly
        }

        It 'refuses a refresh of a tenant only the other role covers' {
            $Response = Invoke-EndpointAs -Role 'settings-a', 'helpdesk-all' -Endpoint 'ExecTenantRefresh' -Body @{ tenantFilter = 'b.example' }

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match 'CIPP\.AppSettings\.ReadWrite'
            Should -Invoke Get-Tenants -Times 0 -Exactly -ParameterFilter { $TriggerRefresh }
        }

        It 'refreshes the tenant its settings role covers' {
            $Response = Invoke-EndpointAs -Role 'settings-a', 'helpdesk-all' -Endpoint 'ExecTenantRefresh' -Body @{ tenantFilter = 'a.example' }

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Get-Tenants -Times 1 -Exactly -ParameterFilter { $TriggerRefresh -and $TenantFilter -eq 'a.example' }
        }
    }

    Context 'a settings role that blocks ExecTenantRefresh' {
        It 'refuses a refresh of all tenants' {
            $Response = Invoke-EndpointAs -Role 'settings-all-refresh-block' -Endpoint 'ExecTenantRefresh'

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match 'blocks ExecTenantRefresh'
            Should -Invoke Start-CIPPOrchestrator -Times 0 -Exactly
        }
    }

    Context 'a settings role that blocks another endpoint' {
        It 'clears the cache' {
            $Response = Invoke-EndpointAs -Role 'settings-all-other-block' -Endpoint 'ExecClearCache'

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Remove-CIPPCache -Times 1 -Exactly
        }
    }

    Context 'a caller with the application settings permission on all tenants (<Role>)' -ForEach @(@{ Role = 'admin' }, @{ Role = 'settings-all' }) {
        It 'clears the cache and queues a tenant refresh' {
            $Response = Invoke-EndpointAs -Role $Role -Endpoint 'ExecClearCache' -Body ([pscustomobject]@{ TenantsOnly = $true })

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            $Response.Body.Results | Should -Be 'Cache has been cleared and a tenant refresh is queued.'
            Should -Invoke Remove-CIPPCache -Times 1 -Exactly -ParameterFilter { $TenantsOnly -eq $true }
            Should -Invoke Start-CIPPOrchestrator -Times 1 -Exactly
        }

        It 'queues a refresh of all tenants' {
            $Response = Invoke-EndpointAs -Role $Role -Endpoint 'ExecTenantRefresh'

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            $Response.Body.Results | Should -Be 'Refresh of all tenants queued. The list updates once it completes.'
            Should -Invoke Start-CIPPOrchestrator -Times 1 -Exactly
        }

        It 'refreshes one tenant' {
            $Response = Invoke-EndpointAs -Role $Role -Endpoint 'ExecTenantRefresh' -Body @{ tenantFilter = 'b.example' }

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            $Response.Body.Results | Should -Be 'Refreshed tenant B (b.example).'
            Should -Invoke Get-Tenants -Times 1 -Exactly -ParameterFilter { $TriggerRefresh -and $TenantFilter -eq 'b.example' }
        }
    }

    Context 'a plain list call' {
        It 'returns the tenants <Role> may see without looking up permissions' -ForEach @(
            @{ Role = 'readonly'; Expected = @('t-a', 't-b') }
            @{ Role = 'settings-a'; Expected = @('t-a') }
        ) {
            $Response = Invoke-EndpointAs -Role $Role

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            @($Response.Body).customerId | Should -Be $Expected
            Should -Invoke Get-CippHttpPermissions -Times 0 -Exactly
            Should -Invoke Get-Tenants -Times 0 -Exactly -ParameterFilter { $TriggerRefresh }
        }

        It 'ignores the old cache clear and refresh parameters' {
            $Response = Invoke-EndpointAs -Role 'admin' -Body @{ ClearCache = $true } -Query @{ TriggerRefresh = 'true' }

            @($Response.Body).customerId | Should -Be @('t-a', 't-b')
            Should -Invoke Remove-CIPPCache -Times 0 -Exactly
            Should -Invoke Start-CIPPOrchestrator -Times 0 -Exactly
            Should -Invoke Get-Tenants -Times 0 -Exactly -ParameterFilter { $TriggerRefresh }
        }
    }
}
