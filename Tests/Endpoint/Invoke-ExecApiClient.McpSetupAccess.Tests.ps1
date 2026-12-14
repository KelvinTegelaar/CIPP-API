# Who may turn MCP Access on and save MCP callbacks through ExecApiClient.
#
# The access decision is the real one (Test-CIPPAccess, Assert-CippTenantAccess, Get-CippRequestAllowedPermissions,
# Get-CippAllowedPermissions); only storage, Graph, the API-client lookup and the app setup are mocked.

BeforeDiscovery {
    $Refused = @(
        @{ Caller = 'an editor'; Role = @('editor') }
        @{ Caller = 'a role holding the permission for one tenant'; Role = @('settings-a') }
        @{ Caller = 'one role covering all tenants and another holding the permission for one tenant'; Role = @('extension-all', 'settings-a') }
        @{ Caller = 'an API client holding editor'; Role = @('editor'); ApiClient = $true }
    )
    $Allowed = @(
        @{ Caller = 'an admin'; Role = @('admin') }
        @{ Caller = 'a superadmin'; Role = @('superadmin') }
        @{ Caller = 'a role holding the permission for all tenants'; Role = @('settings-all') }
    )
}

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

    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter, $Property) }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Test-CippApiClientRoleGrant { param($Request, $Role) @{ Allowed = $true } }
    function New-CIPPAPIConfig { param($Headers, $ClientId, $AppName, [switch]$ResetSecret) }
    function Set-CIPPMCPClientApp { param($AppId, $Headers) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippProtectedAppId { @() }
    function New-GraphGetRequest { param($uri, $NoAuthCheck, $asapp) }
    function New-GraphPOSTRequest { param($uri, $type, $Body, $NoAuthCheck, $asapp) }
    function Get-CippApiClient { param($AppId) }
    function Test-IpInRange { param($IPAddress, $Range) $false }
    function Get-CIPPRoleIPRanges { param($Roles) @('Any') }
    function Get-CIPPRolePermissions { param($RoleName) }
    function Get-CippHttpPermissions { }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $AuthDir 'Get-CippMcpKnownClients.ps1')
    . (Join-Path $AuthDir 'Test-CippRoleTenantScope.ps1')
    . (Join-Path $AuthDir 'Expand-CippScopeTenantItem.ps1')
    . (Join-Path $AuthDir 'Resolve-CippImpersonation.ps1')
    . (Join-Path $AuthDir 'Get-CippAllowedPermissions.ps1')
    . (Join-Path $AuthDir 'Get-CippRequestAllowedPermissions.ps1')
    . (Join-Path $AuthDir 'Assert-CippTenantAccess.ps1')
    . (Join-Path $AuthDir 'Test-CIPPAccess.ps1')
    . (Join-Path $PrivateAuthDir 'Get-CippRequestIPAddress.ps1')
    . (Join-Path $PrivateAuthDir 'Find-CippBaseRole.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ExecApiClient.ps1')

    $script:SavedRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    $script:CIPPFunctionPermissions = @{
        'Invoke-ExecApiClient' = @{ Role = 'CIPP.Extension.ReadWrite'; Functionality = 'Entrypoint' }
    }
    $script:CIPPBaseRoles = Get-Content (Join-Path $RepoRoot 'Config/cipp-roles.json') -Raw | ConvertFrom-Json

    $script:AppId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    $Settings = @('CIPP.Extension.ReadWrite', 'CIPP.AppSettings.ReadWrite')
    $script:Roles = @{
        'settings-all'  = @{ Permissions = $Settings; AllowedTenants = @('AllTenants') }
        'settings-a'    = @{ Permissions = $Settings; AllowedTenants = @('t-a') }
        'extension-all' = @{ Permissions = @('CIPP.Extension.ReadWrite'); AllowedTenants = @('AllTenants') }
    }

    # The router checks the endpoint's own permission before the endpoint runs; so does this.
    function Invoke-ExecApiClientAs {
        param([string[]]$Role, [switch]$ApiClient, $Body)
        $script:CallerRoles = @($Role)
        $Headers = if ($ApiClient) {
            @{ 'x-ms-client-principal-idp' = 'aad'; 'x-ms-client-principal-name' = '11111111-1111-1111-1111-111111111111'; 'x-forwarded-for' = '1.2.3.4' }
        } else {
            $Principal = @{ userDetails = 'tech@example.com'; userRoles = @('authenticated', 'anonymous') + @($Role) } | ConvertTo-Json -Compress
            @{ 'x-ms-client-principal' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Principal)) }
        }
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecApiClient' }; Headers = $Headers; Query = [pscustomobject]@{}; Body = [pscustomobject]$Body }
        $null = Test-CIPPAccess -Request $Request
        Invoke-ExecApiClient -Request $Request -TriggerMetadata $null
    }
}

AfterAll {
    $env:CIPPRootPath = $script:SavedRootPath
}

Describe 'Invoke-ExecApiClient MCP connector setup by role' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock Get-CippHttpPermissions { @('CIPP.Core.Read', 'CIPP.Extension.Read', 'CIPP.Extension.ReadWrite', 'CIPP.AppSettings.Read', 'CIPP.AppSettings.ReadWrite') }
        Mock Get-CippApiClient { [pscustomobject]@{ AppName = 'TestApp'; Role = $script:CallerRoles; IPRange = @('Any') } }
        Mock Get-CIPPRolePermissions {
            if (-not $script:Roles.ContainsKey($RoleName)) { throw "Role $RoleName not found." }
            $Definition = $script:Roles[$RoleName]
            [pscustomobject]@{ Role = $RoleName; Permissions = $Definition.Permissions; AllowedTenants = $Definition.AllowedTenants; BlockedTenants = @(); BlockedEndpoints = @() }
        }
        Mock Get-Tenants {
            @(
                [pscustomobject]@{ customerId = 't-a'; defaultDomainName = 'a.example'; initialDomainName = 'a.onmicrosoft.com'; displayName = 'A' }
                [pscustomobject]@{ customerId = 't-b'; defaultDomainName = 'b.example'; initialDomainName = 'b.onmicrosoft.com'; displayName = 'B' }
            )
        }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ApiClients'; RowKey = $script:AppId; AppName = 'Client'; Role = 'readonly'; IPRange = '[]'; Enabled = $true; MCPAllowed = $true } }
        Mock Add-CIPPAzDataTableEntity { }
        Mock New-CIPPAPIConfig { [pscustomobject]@{ ApplicationID = 'new-app'; AppName = 'New Client'; Results = 'ok' } }
        Mock Set-CIPPMCPClientApp { @{ Success = $true; ResourceAppId = 'resource-app' } }
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'object-id'; web = @{ redirectUris = @() } } }
        Mock New-GraphPOSTRequest { }
    }

    Context 'saving callbacks on an MCP client' {
        BeforeAll {
            $script:SetCallbacks = @{ Action = 'SetMcpRedirectUris'; ClientId = $script:AppId; PublicRedirectUris = @('https://provider.example/callback') }
        }

        It 'refuses <Caller>, before any lookup' -ForEach $Refused {
            $Response = Invoke-ExecApiClientAs -Role $Role -ApiClient:([bool]$ApiClient) -Body $script:SetCallbacks

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results.resultText | Should -Match 'CIPP\.AppSettings\.ReadWrite for all tenants'
            Should -Invoke Get-CIPPAzDataTableEntity -Times 0 -Exactly
            Should -Invoke New-GraphGetRequest -Times 0 -Exactly
            Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        }

        It 'saves them for <Caller>' -ForEach $Allowed {
            $Response = Invoke-ExecApiClientAs -Role $Role -Body $script:SetCallbacks

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $type -eq 'PATCH' -and $Body -match 'provider\.example' }
        }
    }

    Context 'turning MCP Access on for a new client' {
        It 'refuses <Caller>, before anything is created' -ForEach $Refused {
            $Body = @{ Action = 'AddUpdate'; AppName = 'New Client'; Role = [pscustomobject]@{ value = $Role[0] }; Enabled = $true; MCPAllowed = $true }

            $Response = Invoke-ExecApiClientAs -Role $Role -ApiClient:([bool]$ApiClient) -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results[0].resultText | Should -Match 'CIPP\.AppSettings\.ReadWrite for all tenants'
            Should -Invoke New-CIPPAPIConfig -Times 0 -Exactly
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
            Should -Invoke Set-CIPPMCPClientApp -Times 0 -Exactly
        }

        It 'creates the client for <Caller>' -ForEach $Allowed {
            $Body = @{ Action = 'AddUpdate'; AppName = 'New Client'; Role = [pscustomobject]@{ value = $Role[0] }; Enabled = $true; MCPAllowed = $true }

            $Response = Invoke-ExecApiClientAs -Role $Role -Body $Body

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Set-CIPPMCPClientApp -Times 1 -Exactly -ParameterFilter { $AppId -eq 'new-app' }
        }
    }
}
