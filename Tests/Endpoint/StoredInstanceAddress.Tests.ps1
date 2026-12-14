# Whose save stores the instance address (Config/InstanceProperties/CIPPURL).
#
# The access decision is the real one (Test-CIPPAccess, Assert-CippTenantAccess) and so is the writer
# (Get-CIPPHostname); only storage, the Azure host name lookup, the API-client lookup and Partner Center are mocked.

BeforeDiscovery {
    $NoRoleOnAllTenants = @(
        @{ Caller = 'a role holding the permission for one tenant'; Role = @('settings-a') }
        @{ Caller = 'a role holding the permission for all tenants but one'; Role = @('settings-all-but-b') }
        @{ Caller = 'an API client whose role holds the permission for one tenant'; Role = @('settings-a'); ApiClient = $true }
    )
    $SecondRoleOnAllTenants = @(
        @{ Caller = 'one role holding the permission for one tenant and another covering all tenants without it'; Role = @('settings-a', 'integrations-all') }
    )
    $SomeTenants = @($NoRoleOnAllTenants; $SecondRoleOnAllTenants)
    $Editors = @(
        @{ Caller = 'an editor'; Role = @('editor') }
        @{ Caller = 'an editor who also holds a role with the permission for all tenants'; Role = @('editor', 'settings-all') }
        @{ Caller = 'an API client holding editor'; Role = @('editor'); ApiClient = $true }
    )
    $AllTenants = @(
        @{ Caller = 'an admin'; Role = @('admin') }
        @{ Caller = 'a superadmin'; Role = @('superadmin') }
        @{ Caller = 'a role holding the permission for all tenants'; Role = @('settings-all') }
        @{ Caller = 'an API client holding admin'; Role = @('admin'); ApiClient = $true }
        @{ Caller = 'an API client whose role holds the permission for all tenants'; Role = @('settings-all'); ApiClient = $true }
    )
    # The built-in editor cannot save a standards template, so only the integration save can reach it.
    # Integration settings are saved only by a caller with a role that reaches all tenants.
    $Saves = @(
        @{ Save = 'integration settings'; Endpoint = 'ExecExtensionsConfig'; NotStored = @($SecondRoleOnAllTenants; $Editors) }
        @{ Save = 'standards template'; Endpoint = 'AddStandardsTemplate'; NotStored = $SomeTenants }
    )
}

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication'
    $PrivateAuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Private/Authentication'
    $Http = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions'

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
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Register-CIPPExtensionScheduledTasks { param([switch]$Reschedule, $NextSync, $Extensions) }
    function Get-CIPPPartnerTenantList { }
    function New-CIPPGraphSubscription { param($TenantFilter, [switch]$PartnerCenter, $PartnerTenantId, $BaseURL, $EventType, $Headers) }
    function Get-CIPPSiteHostname { param([switch]$IncludeStatus, [switch]$NoFallback) }
    function Get-CippApiClient { param($AppId) }
    function Test-IpInRange { param($IPAddress, $Range) $false }
    function Get-CIPPRoleIPRanges { param($Roles) @('Any') }
    function Get-CIPPRolePermissions { param($RoleName) }
    function Get-CippAccessScopeVersion { 'v1' }
    function Get-CIPPAuthentication { }
    function Get-CippKeyVaultName { }
    function Get-CippKeyVaultSecret { param($VaultName, $Name, [switch]$AsPlainText) }
    function New-GraphBulkRequest { param($Requests, $tenantid, $NoAuthCheck) }
    function New-GraphPOSTRequest { param($type, $Uri, $Body, $tenantid, $NoAuthCheck) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Functions/Get-CIPPHostname.ps1')
    . (Join-Path $AuthDir 'Test-CippRoleTenantScope.ps1')
    . (Join-Path $AuthDir 'Expand-CippScopeTenantItem.ps1')
    . (Join-Path $AuthDir 'Get-CippAccessScopeRule.ps1')
    . (Join-Path $AuthDir 'Resolve-CippImpersonation.ps1')
    . (Join-Path $AuthDir 'Assert-CippTenantAccess.ps1')
    . (Join-Path $AuthDir 'Test-CIPPAccess.ps1')
    . (Join-Path $PrivateAuthDir 'Get-CippRequestIPAddress.ps1')
    . (Join-Path $PrivateAuthDir 'Find-CippBaseRole.ps1')
    . (Join-Path $Http 'CIPP/Extensions/Invoke-ExecExtensionsConfig.ps1')
    . (Join-Path $Http 'Tenant/Standards/Invoke-AddStandardsTemplate.ps1')
    . (Join-Path $Http 'CIPP/Core/Invoke-ExecPartnerWebhook.ps1')
    . (Join-Path $Http 'CIPP/Setup/Invoke-ExecListAppId.ps1')

    $script:SavedRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    $script:CIPPFunctionPermissions = @{
        'Invoke-ExecExtensionsConfig' = @{ Role = 'CIPP.Extension.ReadWrite'; Functionality = 'Entrypoint' }
        'Invoke-AddStandardsTemplate' = @{ Role = 'Tenant.Standards.ReadWrite'; Functionality = 'Entrypoint,AnyTenant' }
        'Invoke-ExecPartnerWebhook'   = @{ Role = 'CIPP.AppSettings.ReadWrite'; Functionality = 'Entrypoint' }
        'Invoke-ExecListAppId'        = @{ Role = 'CIPP.AppSettings.ReadWrite'; Functionality = 'Entrypoint' }
    }
    $script:CIPPBaseRoles = Get-Content (Join-Path $RepoRoot 'Config/cipp-roles.json') -Raw | ConvertFrom-Json

    $Saving = @('CIPP.Extension.ReadWrite', 'Tenant.Standards.ReadWrite')
    $script:Roles = @{
        'settings-all'       = @{ Permissions = @($Saving; 'CIPP.AppSettings.ReadWrite'); AllowedTenants = @('AllTenants') }
        'settings-a'         = @{ Permissions = @($Saving; 'CIPP.AppSettings.ReadWrite'); AllowedTenants = @('t-a') }
        'settings-all-but-b' = @{ Permissions = @($Saving; 'CIPP.AppSettings.ReadWrite'); AllowedTenants = @('AllTenants'); BlockedTenants = @('t-b') }
        'integrations-all'   = @{ Permissions = $Saving; AllowedTenants = @('AllTenants') }
    }

    # The router checks the endpoint's own permission before the endpoint runs; so does this.
    function Invoke-SaveAs {
        param([string]$Endpoint, [string[]]$Role, [switch]$ApiClient)
        $script:CallerRoles = @($Role)
        $Principal = @{ userDetails = 'tech@example.com'; userRoles = @('authenticated'; 'anonymous'; $Role) } | ConvertTo-Json -Compress
        $Headers = @{
            'x-ms-client-principal' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Principal))
            'x-ms-original-url'     = "https://cipp.example.com/api/$Endpoint"
        }
        if ($ApiClient) {
            $Headers['x-ms-client-principal-idp'] = 'aad'
            $Headers['x-ms-client-principal-name'] = '11111111-1111-1111-1111-111111111111'
            $Headers['x-forwarded-for'] = '1.2.3.4'
        }
        $Query = @{}
        $Body = switch ($Endpoint) {
            'ExecExtensionsConfig' { @{ Hudu = [pscustomobject]@{ Enabled = $true; APIKey = 'SentToKeyVault' } } }
            'AddStandardsTemplate' { @{ templateName = 'T'; tenantFilter = @([pscustomobject]@{ value = 'a.example'; type = 'Tenant' }) } }
            'ExecPartnerWebhook' { $Query = @{ Action = 'CreateSubscription' }; @{ enabled = $true } }
            'ExecListAppId' { @{} }
        }
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = $Endpoint }; Headers = $Headers; Query = [pscustomobject]$Query; Body = [pscustomobject]$Body }
        $null = Test-CIPPAccess -Request $Request
        & "Invoke-$Endpoint" -Request $Request -TriggerMetadata $null
    }
}

AfterAll {
    $env:CIPPRootPath = $script:SavedRootPath
}

Describe 'Stored instance address' {
    BeforeEach {
        $script:CippAccessScopeRuleCache = @{}
        Mock Write-LogMessage { }
        Mock Register-CIPPExtensionScheduledTasks { }
        Mock Get-CippApiClient { [pscustomobject]@{ AppName = 'TestApp'; Role = $script:CallerRoles; IPRange = @('Any') } }
        Mock Get-CIPPRolePermissions {
            if (-not $script:Roles.ContainsKey($RoleName)) { throw "Role $RoleName not found." }
            $Definition = $script:Roles[$RoleName]
            [pscustomobject]@{ Role = $RoleName; Permissions = $Definition.Permissions; AllowedTenants = $Definition.AllowedTenants; BlockedTenants = @($Definition.BlockedTenants | Where-Object { $_ }); BlockedEndpoints = @() }
        }
        Mock Get-Tenants {
            @(
                [pscustomobject]@{ customerId = 't-a'; defaultDomainName = 'a.example'; initialDomainName = 'a.onmicrosoft.com'; displayName = 'A' }
                [pscustomobject]@{ customerId = 't-b'; defaultDomainName = 'b.example'; initialDomainName = 'b.onmicrosoft.com'; displayName = 'B' }
            )
        }
        Mock Get-CIPPSiteHostname { [pscustomobject]@{ Discovered = $false; CustomHostnames = @(); Error = 'not on App Service' } }
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -match 'CIPPURL') { [pscustomobject]@{ Value = 'cipp-before.example' } }
            elseif ($Filter -match 'CippExtensions') { [pscustomobject]@{ config = '{"Hudu":{"APIKey":"SentToKeyVault"}}' } }
        }
        Mock Add-CIPPAzDataTableEntity { }
        Mock New-CIPPGraphSubscription { 'Created Partner Center Webhook subscription' }
    }

    Context 'the <Save> save' -ForEach $Saves {
        It 'saves and leaves the address as it is for <Caller>' -ForEach $NotStored {
            $Response = Invoke-SaveAs -Endpoint $Endpoint -Role $Role -ApiClient:([bool]$ApiClient)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -ne 'CIPPURL' }
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly -ParameterFilter { $Entity.RowKey -eq 'CIPPURL' }
        }

        It 'saves and stores the address for <Caller>' -ForEach $AllTenants {
            $Response = Invoke-SaveAs -Endpoint $Endpoint -Role $Role -ApiClient:([bool]$ApiClient)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -ne 'CIPPURL' }
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
                $Entity.PartitionKey -eq 'InstanceProperties' -and $Entity.RowKey -eq 'CIPPURL' -and $Entity.Value -eq 'cipp.example.com'
            }
        }

        It 'stores the custom domain bound in Azure ahead of the address of the request' {
            Mock Get-CIPPSiteHostname { [pscustomobject]@{ Discovered = $true; CustomHostnames = @('portal.example.com'); PreferredHostname = 'portal.example.com' } }

            $null = Invoke-SaveAs -Endpoint $Endpoint -Role 'admin'

            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -eq 'CIPPURL' -and $Entity.Value -eq 'portal.example.com' }
        }

        It 'still saves when the address cannot be written' {
            Mock Add-CIPPAzDataTableEntity { throw 'The table is not available.' } -ParameterFilter { $Entity.RowKey -eq 'CIPPURL' }

            $Response = Invoke-SaveAs -Endpoint $Endpoint -Role 'admin'

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -eq 'CIPPURL' }
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -ne 'CIPPURL' }
        }
    }

    Context 'the integration settings save without a role on all tenants' {
        It 'is refused for <Caller>, before anything is stored' -ForEach $NoRoleOnAllTenants {
            $Response = Invoke-SaveAs -Endpoint 'ExecExtensionsConfig' -Role $Role -ApiClient:([bool]$ApiClient)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match 'requires access to all tenants'
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        }
    }

    Context 'the Automated Onboarding save' {
        It 'is refused for <Caller>, before anything is registered or stored' -ForEach $SomeTenants {
            $Response = Invoke-SaveAs -Endpoint 'ExecPartnerWebhook' -Role $Role -ApiClient:([bool]$ApiClient)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -Match 'CIPP\.AppSettings\.ReadWrite for all tenants'
            Should -Invoke New-CIPPGraphSubscription -Times 0 -Exactly
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'registers the webhook and stores the address for <Caller>' -ForEach $AllTenants {
            $Response = Invoke-SaveAs -Endpoint 'ExecPartnerWebhook' -Role $Role -ApiClient:([bool]$ApiClient)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke New-CIPPGraphSubscription -Times 1 -Exactly -ParameterFilter { $PartnerCenter -and $BaseURL -eq 'cipp.example.com' }
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -eq 'CIPPURL' -and $Entity.Value -eq 'cipp.example.com' }
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -eq 'PartnerWebhookOnboarding' -and $Entity.Enabled }
        }
    }

    Context 'the application registration read' {
        BeforeEach {
            Mock Get-CIPPAuthentication { }
            Mock New-GraphPOSTRequest { }
            Mock New-GraphBulkRequest {
                @([pscustomobject]@{ id = 'application'; body = [pscustomobject]@{ id = 'app-object-id'; web = [pscustomobject]@{ redirectUris = @('https://cipp-before.example/authredirect') } } })
            }
        }

        It 'answers <Caller> and leaves the registration as it is' -ForEach $SomeTenants {
            $Response = Invoke-SaveAs -Endpoint 'ExecListAppId' -Role $Role -ApiClient:([bool]$ApiClient)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            $Response.Body.refreshUrl | Should -Match 'redirect_uri=https://cipp\.example\.com/api/ExecSAMSetup'
            Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        }

        It 'answers <Caller> and adds this address to the registration' -ForEach $AllTenants {
            $Response = Invoke-SaveAs -Endpoint 'ExecListAppId' -Role $Role -ApiClient:([bool]$ApiClient)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $Body -match 'https://cipp\.example\.com/authredirect' }
        }
    }
}
