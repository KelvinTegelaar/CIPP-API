# Pester tests for MCP client handling in Invoke-ExecApiClient (AddUpdate).
#
# Split-app model: an MCPAllowed API client is an OAuth *client* (the app a connector signs in as),
# and the dedicated CIPP-MCP app is the shared resource. Several MCPAllowed clients may coexist, each
# with its own redirects, so saving one must NOT clear MCP Access on the others. Enabling
# MCP on a client configures it via Set-CIPPMCPClientApp.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ExecApiClient.ps1'
    if (-not (Test-Path $FunctionPath)) { throw "Could not locate Invoke-ExecApiClient.ps1 at $FunctionPath" }

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter, $Property) }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Test-CippApiClientRoleGrant { param($Request, $Role) @{ Allowed = $true; Message = '' } }
    function New-CIPPAPIConfig { param($Headers, $ClientId, $AppName, [switch]$ResetSecret) [pscustomobject]@{ ApplicationID = 'new-app'; AppName = 'New Client'; Results = 'ok' } }
    function Set-CIPPMCPClientApp { param($AppId, $Headers) @{ Success = $true; ClientAppId = $AppId; ResourceAppId = 'resource-app' } }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippProtectedAppId { @() }
    function New-GraphGetRequest { param($uri, $NoAuthCheck, $asapp, [switch]$ComplexFilter) }
    function Get-CIPPSiteHostname { param([switch]$AsRedirectUri) }
    function New-GraphPOSTRequest { param($uri, $type, $Body, $NoAuthCheck, $asapp) }
    function Remove-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Assert-CippTenantAccess { param($Request, $TenantFilter, $RequiredPermission) }

    . $FunctionPath
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Get-CippMcpKnownClients.ps1')

    function New-AddUpdateRequest {
        param([bool]$McpAllowed)
        [pscustomobject]@{
            Headers = @{}
            Query   = [pscustomobject]@{ Action = 'AddUpdate' }
            Params  = @{ CIPPEndpoint = 'ExecApiClient' }
            Body    = [pscustomobject]@{
                Action     = 'AddUpdate'
                AppName    = 'New Client'
                Role       = [pscustomobject]@{ value = 'readonly' }
                Enabled    = $true
                MCPAllowed = $McpAllowed
                IpRange    = [pscustomobject]@{ value = @() }
            }
        }
    }
}

Describe 'Invoke-ExecApiClient - MCP client configuration' {
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Set-CIPPMCPClientApp -MockWith { @{ Success = $true; ClientAppId = $AppId; ResourceAppId = 'resource-app' } }

        # The new client's RowKey lookup finds nothing (it's new); the unfiltered roster scan returns
        # an existing client that already holds MCP Access.
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $null } -ParameterFilter { $Filter -like 'RowKey eq*' }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
            @(
                [pscustomobject]@{ PartitionKey = 'ApiClients'; RowKey = 'other-mcp'; AppName = 'Other MCP'; Role = 'readonly'; MCPAllowed = $true; Enabled = $true }
                [pscustomobject]@{ PartitionKey = 'ApiClients'; RowKey = 'plain'; AppName = 'Plain'; Role = 'readonly'; MCPAllowed = $false; Enabled = $true }
            )
        } -ParameterFilter { -not $Filter }

        $script:SavedEntities = [System.Collections.Generic.List[object]]::new()
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith {
            $script:SavedEntities.Add(($Entity | ConvertTo-Json -Depth 6 | ConvertFrom-Json))
        }
    }

    It 'allows multiple MCP clients - saving one does not clear MCP Access on others' {
        $null = Invoke-ExecApiClient -Request (New-AddUpdateRequest -McpAllowed $true)

        ($script:SavedEntities | Where-Object { $_.RowKey -eq 'other-mcp' }) | Should -BeNullOrEmpty
    }

    It 'configures the saved client as an MCP OAuth client' {
        $null = Invoke-ExecApiClient -Request (New-AddUpdateRequest -McpAllowed $true)

        Should -Invoke Set-CIPPMCPClientApp -Times 1 -Exactly -ParameterFilter { $AppId -eq 'new-app' }
    }

    It 'does not configure MCP when the saved client is not MCP-enabled' {
        $null = Invoke-ExecApiClient -Request (New-AddUpdateRequest -McpAllowed $false)

        Should -Invoke Set-CIPPMCPClientApp -Times 0 -Exactly
    }
}

Describe 'Invoke-ExecApiClient - protected SSO/SAM apps' {
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Get-CippProtectedAppId -MockWith { @('sso-app', 'sam-app') }
        Mock -CommandName New-CIPPAPIConfig -MockWith { }
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith { }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { [pscustomobject]@{ RowKey = 'sso-app'; AppName = 'CIPP-SSO'; Role = 'readonly' } }
    }

    It 'hides protected apps from the existing-app picker' {
        Mock -CommandName New-GraphGetRequest -MockWith { @([pscustomobject]@{ appId = 'sso-app' }, [pscustomobject]@{ appId = 'api-app' }) }
        $Request = [pscustomobject]@{ Headers = @{}; Query = [pscustomobject]@{ Action = 'ListAvailable' }; Body = $null }

        $Response = Invoke-ExecApiClient -Request $Request

        @($Response.Body.Results.appId) | Should -Be @('api-app')
    }

    It 'refuses to add a protected app as an existing client' {
        $Request = [pscustomobject]@{
            Headers = @{}
            Query   = [pscustomobject]@{ Action = 'AddUpdate' }
            Body    = [pscustomobject]@{ Action = 'AddUpdate'; ClientId = [pscustomobject]@{ value = 'sso-app' }; Role = [pscustomobject]@{ value = 'readonly' }; CIPPAPI = @{ ResetSecret = $true } }
        }

        $Response = Invoke-ExecApiClient -Request $Request

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        Should -Invoke New-CIPPAPIConfig -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'refuses to reset the secret of a protected app' {
        $Request = [pscustomobject]@{ Headers = @{}; Query = [pscustomobject]@{ Action = 'ResetSecret' }; Body = [pscustomobject]@{ ClientId = 'sso-app' } }

        $Response = Invoke-ExecApiClient -Request $Request

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        Should -Invoke New-CIPPAPIConfig -Times 0 -Exactly
    }
}

Describe 'Invoke-ExecApiClient - deleting a client' {
    BeforeEach {
        $env:WEBSITE_SITE_NAME = 'cipp-site'
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Get-CippProtectedAppId -MockWith { @('11111111-1111-1111-1111-111111111111') }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { }
        Mock -CommandName Remove-CIPPAzDataTableEntity -MockWith { }
        Mock -CommandName New-GraphPOSTRequest -MockWith { }
    }
    AfterEach { $env:WEBSITE_SITE_NAME = $null }

    It 'refuses a ClientId that is not a GUID before any lookup' {
        Mock -CommandName New-GraphGetRequest -MockWith { }
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecApiClient' }; Headers = @{}; Query = [pscustomobject]@{}; Body = [pscustomobject]@{ Action = 'Delete'; RemoveAppReg = $true; ClientId = "00000000-0000-0000-0000-000000000000' or appId eq '11111111-1111-1111-1111-111111111111" } }

        $Response = Invoke-ExecApiClient -Request $Request

        $Response.StatusCode | Should -Be 400
        Should -Invoke New-GraphGetRequest -Times 0
        Should -Invoke New-GraphPOSTRequest -Times 0
    }

    It 'never deletes an app registration the lookup returned for a different or protected appId' {
        Mock -CommandName New-GraphGetRequest -MockWith { [pscustomobject]@{ id = 'object-id'; appId = '11111111-1111-1111-1111-111111111111'; web = @{ redirectUris = @('https://cipp-site.azurewebsites.net/.auth/callback') } } }
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecApiClient' }; Headers = @{}; Query = [pscustomobject]@{}; Body = [pscustomobject]@{ Action = 'Delete'; RemoveAppReg = $true; ClientId = '22222222-2222-2222-2222-222222222222' } }

        $null = Invoke-ExecApiClient -Request $Request

        Should -Invoke New-GraphPOSTRequest -Times 0
    }

    It 'deletes the app registration of a normal API client' {
        Mock -CommandName New-GraphGetRequest -MockWith { [pscustomobject]@{ id = 'object-id'; appId = '22222222-2222-2222-2222-222222222222'; web = @{ redirectUris = @('https://cipp-site.azurewebsites.net/.auth/callback') } } }
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecApiClient' }; Headers = @{}; Query = [pscustomobject]@{}; Body = [pscustomobject]@{ Action = 'Delete'; RemoveAppReg = $true; ClientId = '22222222-2222-2222-2222-222222222222' } }

        $null = Invoke-ExecApiClient -Request $Request

        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $uri -eq 'https://graph.microsoft.com/v1.0/applications/object-id' -and $type -eq 'DELETE' }
    }
}

Describe 'Invoke-ExecApiClient - adopting an existing app registration' {
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Get-CippProtectedAppId -MockWith { @() }
        Mock -CommandName New-CIPPAPIConfig -MockWith { [pscustomobject]@{ ApplicationID = $script:AppId; AppName = 'Adopted'; Results = 'ok' } }
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith { }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { }
        Mock -CommandName Get-CIPPSiteHostname -MockWith { @('https://cipp.contoso.com/.auth/login/aad/callback') }
        $script:AppId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
        $script:Request = [pscustomobject]@{
            Headers = @{}
            Query   = [pscustomobject]@{ Action = 'AddUpdate' }
            Params  = @{ CIPPEndpoint = 'ExecApiClient' }
            Body    = [pscustomobject]@{ Action = 'AddUpdate'; ClientId = [pscustomobject]@{ value = $script:AppId }; Role = [pscustomobject]@{ value = 'readonly' }; Enabled = $true; IpRange = [pscustomobject]@{ value = @() }; CIPPAPI = @{ ResetSecret = $true } }
        }
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'an app with no sign-in callback'; App = @{ signInAudience = 'AzureADMyOrg'; web = @{ redirectUris = @('https://other.example/callback') } } }
        @{ Name = 'an app whose callback belongs to another site'; App = @{ signInAudience = 'AzureADMyOrg'; web = @{ redirectUris = @('https://portal.fabrikam.com/.auth/login/aad/callback') } } }
        @{ Name = 'a multi-tenant app'; App = @{ signInAudience = 'AzureADMultipleOrgs'; web = @{ redirectUris = @('https://cipp.contoso.com/.auth/login/aad/callback') } } }
        @{ Name = 'an app that does not exist'; App = $null }
    ) {
        Mock -CommandName New-GraphGetRequest -MockWith { if ($App) { [pscustomobject]$App } }

        $Response = Invoke-ExecApiClient -Request $script:Request

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        Should -Invoke New-CIPPAPIConfig -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'adopts an app that carries this site sign-in callback' {
        Mock -CommandName New-GraphGetRequest -MockWith { [pscustomobject]@{ signInAudience = 'AzureADMyOrg'; web = @{ redirectUris = @('https://old.example/x', 'https://cipp.contoso.com/.auth/login/aad/callback') } } }

        Invoke-ExecApiClient -Request $script:Request | Out-Null

        Should -Invoke New-CIPPAPIConfig -Times 1 -Exactly
    }

    It 'accepts any sign-in callback when the site hostnames are unknown' {
        Mock -CommandName Get-CIPPSiteHostname -MockWith { }
        Mock -CommandName New-GraphGetRequest -MockWith { [pscustomobject]@{ signInAudience = 'AzureADMyOrg'; web = @{ redirectUris = @('https://whatever.example/.auth/login/aad/callback') } } }

        Invoke-ExecApiClient -Request $script:Request | Out-Null

        Should -Invoke New-CIPPAPIConfig -Times 1 -Exactly
    }

    It 'does not look the app up when it is already an API client' {
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { [pscustomobject]@{ RowKey = $script:AppId; PartitionKey = 'ApiClients'; AppName = 'Existing'; Role = 'readonly'; IPRange = '[]'; Enabled = $true; MCPAllowed = $false } }
        Mock -CommandName New-GraphGetRequest -MockWith { }

        Invoke-ExecApiClient -Request $script:Request | Out-Null

        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        Should -Invoke New-CIPPAPIConfig -Times 1 -Exactly
    }
}

Describe 'Invoke-ExecApiClient - MCP connector setup needs CIPP.AppSettings.ReadWrite' {
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Assert-CippTenantAccess -MockWith { throw [System.UnauthorizedAccessException]::new('refused') }
        Mock -CommandName Get-CIPPSiteHostname -MockWith { @('https://cipp.contoso.com/.auth/login/aad/callback') }
        Mock -CommandName New-GraphGetRequest -MockWith { [pscustomobject]@{ id = 'object-id'; signInAudience = 'AzureADMyOrg'; web = @{ redirectUris = @('https://cipp.contoso.com/.auth/login/aad/callback') } } }
        Mock -CommandName New-GraphPOSTRequest -MockWith { }
        Mock -CommandName New-CIPPAPIConfig -MockWith { [pscustomobject]@{ ApplicationID = $script:AppId; AppName = 'Client'; Results = 'ok' } }
        Mock -CommandName Set-CIPPMCPClientApp -MockWith { @{ Success = $true; ResourceAppId = 'resource-app' } }
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith { $script:Saved = $Entity }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $script:StoredClient }
        $script:AppId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
        $script:Saved = $null
        $script:StoredClient = $null
        $script:AddUpdate = [pscustomobject]@{
            Headers = @{}
            Query   = [pscustomobject]@{ Action = 'AddUpdate' }
            Body    = [pscustomobject]@{ Action = 'AddUpdate'; ClientId = [pscustomobject]@{ value = $script:AppId }; Role = [pscustomobject]@{ value = 'readonly' }; Enabled = $true; MCPAllowed = $true; IpRange = [pscustomobject]@{ value = @() } }
        }
        $script:SetCallbacks = [pscustomobject]@{
            Headers = @{}
            Query   = [pscustomobject]@{ Action = 'SetMcpRedirectUris' }
            Body    = [pscustomobject]@{ ClientId = $script:AppId; PublicRedirectUris = @('https://provider.example/callback') }
        }
    }

    It 'refuses to save callbacks when the access check refuses, before any lookup' {
        $script:StoredClient = [pscustomobject]@{ RowKey = $script:AppId; MCPAllowed = $true }

        $Response = Invoke-ExecApiClient -Request $script:SetCallbacks

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
        Should -Invoke Assert-CippTenantAccess -Times 1 -Exactly -ParameterFilter { $TenantFilter -eq 'AllTenants' -and $RequiredPermission -eq 'CIPP.AppSettings.ReadWrite' }
        Should -Invoke Get-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'saves callbacks beside the managed ones when the access check passes' {
        Mock -CommandName Assert-CippTenantAccess -MockWith { }
        $script:StoredClient = [pscustomobject]@{ RowKey = $script:AppId; MCPAllowed = $true }

        $Response = Invoke-ExecApiClient -Request $script:SetCallbacks

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $Public = ($Body | ConvertFrom-Json).publicClient.redirectUris
            $uri -eq 'https://graph.microsoft.com/v1.0/applications/object-id' -and $type -eq 'PATCH' -and $Public -contains 'https://provider.example/callback' -and $Public -contains 'https://claude.ai/api/mcp/auth_callback'
        }
    }

    It 'refuses to turn MCP Access on for <Name>' -ForEach @(
        @{ Name = 'a new client'; ClientId = $null; Stored = $null }
        @{ Name = 'an app registration that is not a client yet'; ClientId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; Stored = $null }
        @{ Name = 'a client that has it off'; ClientId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; Stored = @{ PartitionKey = 'ApiClients'; RowKey = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; AppName = 'Client'; Role = 'readonly'; IPRange = '[]'; Enabled = $true; MCPAllowed = $false } }
        @{ Name = 'a client saved before MCP Access existed'; ClientId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; Stored = @{ PartitionKey = 'ApiClients'; RowKey = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; AppName = 'Client'; Role = 'readonly'; IPRange = '[]'; Enabled = $true } }
    ) {
        if ($Stored) { $script:StoredClient = [pscustomobject]$Stored }
        if (-not $ClientId) {
            $script:AddUpdate.Body.PSObject.Properties.Remove('ClientId')
            $script:AddUpdate.Body | Add-Member -NotePropertyName AppName -NotePropertyValue 'New Client'
        }

        $Response = Invoke-ExecApiClient -Request $script:AddUpdate

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
        Should -Invoke New-CIPPAPIConfig -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke Set-CIPPMCPClientApp -Times 0 -Exactly
    }

    It 'still saves a client whose MCP Access is already on (stored as <Name>)' -ForEach @(
        @{ Name = 'a boolean'; Stored = $true }
        @{ Name = 'a string'; Stored = 'True' }
    ) {
        $script:StoredClient = [pscustomobject]@{ RowKey = $script:AppId; PartitionKey = 'ApiClients'; AppName = 'Client'; Role = 'readonly'; IPRange = '[]'; Enabled = $true; MCPAllowed = $Stored }

        $Response = Invoke-ExecApiClient -Request $script:AddUpdate

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly
        Should -Invoke Set-CIPPMCPClientApp -Times 1 -Exactly -ParameterFilter { $AppId -eq $script:AppId }
    }

    It 'still lets the same caller turn MCP Access off' {
        $script:StoredClient = [pscustomobject]@{ RowKey = $script:AppId; PartitionKey = 'ApiClients'; AppName = 'Client'; Role = 'readonly'; IPRange = '[]'; Enabled = $true; MCPAllowed = $true }
        $script:AddUpdate.Body.MCPAllowed = $false

        $Response = Invoke-ExecApiClient -Request $script:AddUpdate

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $script:Saved.MCPAllowed | Should -BeFalse
        Should -Invoke Set-CIPPMCPClientApp -Times 0 -Exactly
    }

    It 'still lets the same caller add a client without MCP Access' {
        $script:AddUpdate.Body.MCPAllowed = $false

        $Response = Invoke-ExecApiClient -Request $script:AddUpdate

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $script:Saved.MCPAllowed | Should -BeFalse
    }

    It 'turns MCP Access on when the access check passes' {
        Mock -CommandName Assert-CippTenantAccess -MockWith { }
        $script:StoredClient = [pscustomobject]@{ RowKey = $script:AppId; PartitionKey = 'ApiClients'; AppName = 'Client'; Role = 'readonly'; IPRange = '[]'; Enabled = $true; MCPAllowed = $false }

        $Response = Invoke-ExecApiClient -Request $script:AddUpdate

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $script:Saved.MCPAllowed | Should -BeTrue
        Should -Invoke Set-CIPPMCPClientApp -Times 1 -Exactly
    }
}
