# Test-CippApiClientRoleGrant over role rows as the role save stores them, through the real role and permission
# helpers. Only the tables and the tenant list are stand-ins, and the table lookup is exact, as in storage.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication'
    $PrivateAuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Private/Authentication'
    $script:SavedRoot = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot

    function Get-CippAccessScopeVersion { 'v1' }
    function Get-CippHttpPermissions { @('CIPP.Extension.Read', 'CIPP.Extension.ReadWrite', 'Identity.User.Read', 'Identity.User.ReadWrite') }
    function Test-CippHttpPermissionUniverse { param($Permissions) $true }
    function Get-Tenants {
        param([switch]$IncludeErrors)
        [pscustomobject]@{ customerId = 'aaaaaaaa-0000-0000-0000-000000000001'; defaultDomainName = 'a.example.com' }
        [pscustomobject]@{ customerId = 'bbbbbbbb-0000-0000-0000-000000000002'; defaultDomainName = 'b.example.com' }
    }
    function Get-CIPPRoleIPRanges { param($Roles) @('Any') }
    function Test-IpInRange { param($IPAddress, $Range) $false }
    function Get-CippTable { param($tablename) @{ Context = $tablename } }
    function Get-CIPPAzDataTableEntity {
        param($Context, $Filter)
        if ($Filter -match "RowKey eq '([^']*)'") { $script:Tables[$Context][$Matches[1]] }
    }

    . (Join-Path (Split-Path -Parent $AuthDir) 'ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $AuthDir 'Get-CIPPRolePermissions.ps1')
    . (Join-Path $AuthDir 'Get-CippAllowedPermissions.ps1')
    . (Join-Path $AuthDir 'Test-CippApiClientRoleGrant.ps1')
    # The request check and the older role lookup, for the cases that start from a request
    . (Join-Path $AuthDir 'Test-CIPPAccess.ps1')
    . (Join-Path $AuthDir 'Test-CippRoleTenantScope.ps1')
    . (Join-Path $AuthDir 'Resolve-CippImpersonation.ps1')
    . (Join-Path $AuthDir 'Get-CippApiClient.ps1')
    . (Join-Path $AuthDir 'Get-CIPPAccessRole.ps1')
    . (Join-Path $PrivateAuthDir 'Get-CippRequestIPAddress.ps1')
    . (Join-Path $PrivateAuthDir 'Find-CippBaseRole.ps1')

    # A CustomRoles row with the column expressions of Invoke-ExecCustomRole
    function Get-StoredRoleRow {
        param($Name, $Include, $AllowedTenants = @('AllTenants'), $BlockedTenants = @(), $BlockedEndpoints = @(), [bool]$BlockAllTenants)
        [pscustomobject]@{
            PartitionKey      = 'CustomRoles'
            RowKey            = $Name
            Permissions       = '{}'
            PermissionRules   = "$([pscustomobject]@{ Include = @($Include); Exclude = @() } | ConvertTo-Json -Compress -Depth 5)"
            AllowedTenants    = ConvertTo-Json -InputObject @($AllowedTenants) -Compress -Depth 5
            BlockedTenants    = ConvertTo-Json -InputObject @($BlockedTenants) -Compress -Depth 5
            BlockedEndpoints  = "$($BlockedEndpoints | ConvertTo-Json -Compress)"
            BlockAllTenants   = $BlockAllTenants
            BlockTenantGroups = $false
        }
    }
}

AfterAll {
    $env:CIPPRootPath = $script:SavedRoot
}

Describe 'Test-CippApiClientRoleGrant with stored roles' {
    BeforeEach {
        $script:CippRolePermissionCache = $null
        $script:CippApiClientMemo = $null
        $script:CIPPFunctionPermissions = @{ 'Invoke-ExecApiClient' = @{ Role = 'CIPP.Extension.ReadWrite'; Functionality = 'Entrypoint' } }
        $script:Tables = @{}
        foreach ($Table in 'CustomRoles', 'cacheAccessUserRoles', 'ApiClients') {
            $script:Tables[$Table] = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
        }
        $Stored = @(
            Get-StoredRoleRow 'api-manager' 'CIPP.Extension.*'
            Get-StoredRoleRow 'helpdesk-a' 'Identity.User.*' -AllowedTenants 'aaaaaaaa-0000-0000-0000-000000000001'
            Get-StoredRoleRow 'helpdesk-all' 'Identity.User.*' -BlockedEndpoints $null
            Get-StoredRoleRow 'all-but-b' '*' -BlockedTenants 'bbbbbbbb-0000-0000-0000-000000000002'
            Get-StoredRoleRow 'blockedtech' '*' -BlockedEndpoints 'ExecJITAdmin', 'ListUsers'
            Get-StoredRoleRow 'one-block' '*' -BlockedEndpoints 'ExecJITAdmin'
            Get-StoredRoleRow 'no-all-view' '*' -BlockAllTenants $true
            Get-StoredRoleRow 'blockedtech ' '*'
            Get-StoredRoleRow 'BlockedTech' '*'
            Get-StoredRoleRow "blockedtech$([char]0x200B)" '*'
        )
        foreach ($Row in $Stored) { $script:Tables['CustomRoles'][$Row.RowKey] = $Row }
        $script:CippAccessUserContext = [pscustomobject]@{ User = 'tech@example.com'; Roles = @() }
    }

    It 'answers <Allowed> when a caller holding <Caller> names <Role>' -ForEach @(
        @{ Caller = 'api-manager', 'helpdesk-a'; Role = 'helpdesk-all'; Allowed = $false }
        @{ Caller = 'api-manager', 'helpdesk-a'; Role = 'readonly'; Allowed = $false }
        @{ Caller = 'api-manager', 'helpdesk-a'; Role = 'helpdesk-a'; Allowed = $true }
        @{ Caller = 'api-manager', 'helpdesk-a'; Role = 'api-manager'; Allowed = $true }
        @{ Caller = 'blockedtech'; Role = 'editor'; Allowed = $false }
        @{ Caller = 'blockedtech'; Role = 'blockedtech'; Allowed = $true }
        @{ Caller = 'blockedtech', 'one-block'; Role = 'one-block'; Allowed = $false }
        @{ Caller = 'blockedtech', 'one-block'; Role = 'blockedtech'; Allowed = $true }
        @{ Caller = 'all-but-b'; Role = 'editor'; Allowed = $false }
        @{ Caller = 'all-but-b'; Role = 'all-but-b'; Allowed = $true }
        @{ Caller = 'no-all-view'; Role = 'readonly'; Allowed = $false }
        @{ Caller = 'no-all-view'; Role = 'no-all-view'; Allowed = $true }
        @{ Caller = 'api-manager', 'helpdesk-all'; Role = 'readonly'; Allowed = $true }
        @{ Caller = 'api-manager', 'helpdesk-all'; Role = 'helpdesk-all'; Allowed = $true }
        @{ Caller = 'editor'; Role = 'readonly'; Allowed = $true }
        @{ Caller = 'editor'; Role = ''; Allowed = $true }
        @{ Caller = 'editor', 'helpdesk-a'; Role = 'editor'; Allowed = $false }
        @{ Caller = 'admin', 'helpdesk-a'; Role = 'editor'; Allowed = $true }
        @{ Caller = 'api-manager', 'gone-role'; Role = 'api-manager'; Allowed = $false }
    ) {
        $script:CippAccessUserContext.Roles = @($Caller)
        (Test-CippApiClientRoleGrant -Role $Role).Allowed | Should -Be $Allowed
    }

    Context 'a role whose name differs from the caller''s role only by <Label>' -ForEach @(
        @{ Label = 'a trailing space'; Name = 'blockedtech ' }
        @{ Label = 'letter case'; Name = 'BlockedTech' }
        @{ Label = 'an invisible character'; Name = "blockedtech$([char]0x200B)" }
    ) {
        BeforeEach {
            $script:CippAccessUserContext.Roles = @('blockedtech')
        }

        It 'is not the caller''s own role' {
            $Result = Test-CippApiClientRoleGrant -Role $Name
            $Result.Allowed | Should -BeFalse
            $Result.Message | Should -BeLike '*is not one of them.'
        }

        It 'is checked when it is the role an existing client holds' {
            (Test-CippApiClientRoleGrant -Role 'blockedtech', $Name).Allowed | Should -BeFalse
        }

        It 'is compared on its own endpoint blocks when the caller holds it too' {
            $script:CippAccessUserContext.Roles = @('blockedtech', $Name)
            $Result = Test-CippApiClientRoleGrant -Role $Name
            $Result.Allowed | Should -BeFalse
            $Result.Message | Should -BeLike '*does not block ExecJITAdmin, ListUsers*'
            (Test-CippApiClientRoleGrant -Role 'blockedtech').Allowed | Should -BeTrue
        }
    }

    It 'checks a role name made of spaces as that name, not as a client without a role' {
        $script:CippAccessUserContext.Roles = @('editor')
        $Result = Test-CippApiClientRoleGrant -Role ' '
        $Result.Allowed | Should -BeFalse
        $Result.Message | Should -Be "The role ' ' does not exist."
    }

    Context 'the roles come from the request check' {
        It 'holds a signed-in user to the roles of this request when an older cached role row names admin' {
            $script:Tables['cacheAccessUserRoles']['tech@example.com'] = [pscustomobject]@{ PartitionKey = 'AccessUser'; RowKey = 'tech@example.com'; Role = '["admin"]' }
            $Principal = @{ identityProvider = 'aad'; userId = '1'; userDetails = 'tech@example.com'; userRoles = @('authenticated', 'anonymous', 'api-manager', 'helpdesk-a') } | ConvertTo-Json -Compress
            $Request = [pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'ExecApiClient' }
                Headers = @{ 'x-ms-client-principal' = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Principal)); 'x-forwarded-for' = '1.2.3.4' }
                Query   = @{}
                Body    = @{}
            }

            Test-CIPPAccess -Request $Request | Should -BeTrue

            (Test-CippApiClientRoleGrant -Role 'editor').Allowed | Should -BeFalse
            (Test-CippApiClientRoleGrant -Role 'helpdesk-a').Allowed | Should -BeTrue
        }

        It 'holds an API client to its stored role' {
            $ClientId = '11111111-1111-1111-1111-111111111111'
            $script:Tables['ApiClients'][$ClientId] = [pscustomobject]@{ PartitionKey = 'ApiClients'; RowKey = $ClientId; AppName = 'client'; Role = 'blockedtech'; IPRange = '[]'; Enabled = $true }
            $Request = [pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'ExecApiClient' }
                Headers = @{ 'x-ms-client-principal-idp' = 'aad'; 'x-ms-client-principal-name' = $ClientId; 'x-forwarded-for' = '1.2.3.4' }
                Query   = @{}
                Body    = @{}
            }

            Test-CIPPAccess -Request $Request | Should -BeTrue

            (Test-CippApiClientRoleGrant -Role 'editor').Allowed | Should -BeFalse
            (Test-CippApiClientRoleGrant -Role 'blockedtech').Allowed | Should -BeTrue
        }
    }
}
