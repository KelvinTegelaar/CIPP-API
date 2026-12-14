# Regression tests for the tenant-group authorization gap in Test-CIPPAccess.
#
# A requested tenant GROUP ({type:'Group', value:<guid>}) used to resolve to a null $Tenant and fall
# through to an unconditional allow, so a restricted role could target a group it was never granted.
# The fix authorizes a group request by group identity: allow iff the requested group GUID is one of
# the role's granted group entries; otherwise hard-deny. Members are never expanded for the decision.
#
# Driven through the APIClient path (aad idp + GUID principal name), which skips the user/impersonation
# branch and reaches the per-endpoint permission evaluation with a restricted role.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication'
    $FunctionPath = Join-Path $AuthDir 'Test-CIPPAccess.ps1'
    $ScopeHelperPath = Join-Path $AuthDir 'Test-CippRoleTenantScope.ps1'

    # Stubs for the surface the APIClient path touches.
    function Get-CippApiClient { param($AppId) }
    function Test-IpInRange { param($IPAddress, $Range) $false }
    function Get-CIPPRolePermissions { param($Role) }
    function Get-Tenants { param([switch]$IncludeErrors) @() }
    function Get-CippAccessScopeRule { param($Role) }
    function Expand-CIPPTenantGroups { param($TenantFilter) @() }

    . $ScopeHelperPath
    . (Join-Path $AuthDir 'Expand-CippScopeTenantItem.ps1')
    . (Join-Path $AuthDir '../Get-CIPPTenantLookup.ps1')
    . $FunctionPath
    $PrivateAuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Private/Authentication'
    . (Join-Path $PrivateAuthDir 'Get-CippRequestIPAddress.ps1')
    . (Join-Path $PrivateAuthDir 'Find-CippBaseRole.ps1')

    # Bypass the config-file reads by pre-seeding the runspace caches the function guards on.
    $script:CIPPFunctionPermissions = @{
        'Invoke-AddScheduledItem' = @{ Role = 'CIPP.Scheduler.ReadWrite'; Functionality = 'Entrypoint' }
    }
    $script:CIPPBaseRoles = [pscustomobject]@{}

    # A request from an API client, scoped by a restricted custom role, asking to act on a group.
    function New-GroupRequest {
        param([string]$RequestedGroupId)
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'AddScheduledItem' }
            Headers = @{
                'x-ms-client-principal-idp'  = 'aad'
                'x-ms-client-principal-name' = '11111111-1111-1111-1111-111111111111'
                'x-forwarded-for'            = '1.2.3.4'
            }
            Query   = @{}
            Body    = @{ tenantFilter = [pscustomobject]@{ type = 'Group'; value = $RequestedGroupId; label = 'Requested Group' } }
        }
    }

    function New-SelectorRequest {
        param($Selector)
        $Request = New-GroupRequest -RequestedGroupId 'unused'
        $Request.Body = @{ tenantFilter = $Selector }
        $Request
    }

    # The restricted role grants exactly one group ('group-allowed') and nothing else.
    function Set-RestrictedRoleMocks {
        Mock -CommandName Get-CippApiClient -MockWith {
            [pscustomobject]@{ AppName = 'TestApp'; Role = @('grouprole'); IPRange = @('Any') }
        }
        Mock -CommandName Get-CIPPRolePermissions -MockWith {
            [pscustomobject]@{
                Role             = 'grouprole'
                Permissions      = @('CIPP.Scheduler.ReadWrite')
                AllowedTenants   = @([pscustomobject]@{ type = 'Group'; value = 'group-allowed'; label = 'Allowed Group' })
                BlockedTenants   = @()
                BlockedEndpoints = @()
            }
        }
        Mock -CommandName Get-Tenants -MockWith { @() }
    }
}

Describe 'Test-CIPPAccess tenant-group authorization' {
    BeforeEach { Set-RestrictedRoleMocks }

    It 'allows a request for a group the role was granted' {
        $result = Test-CIPPAccess -Request (New-GroupRequest -RequestedGroupId 'group-allowed')
        $result | Should -BeTrue
    }

    It 'denies a request for a group the role was NOT granted' {
        { Test-CIPPAccess -Request (New-GroupRequest -RequestedGroupId 'group-notgranted') } |
            Should -Throw -ExpectedMessage "Your roles don't include the tenant group *"
    }

    It 'authorizes by group identity: members never grant access' {
        # Members are only expanded to find blocked ones; tenants outside the role's own list do not deny a granted group.
        Mock -CommandName Expand-CIPPTenantGroups -MockWith { [pscustomobject]@{ addedFields = [pscustomobject]@{ customerId = 'tenant-outside-role' } } }
        $result = Test-CIPPAccess -Request (New-GroupRequest -RequestedGroupId 'group-allowed')
        $result | Should -BeTrue
    }

    It 'denies a <Type> selector whose value is <Case>' -ForEach @(
        @{ Type = 'Group'; Case = 'empty'; Value = '' }
        @{ Type = 'Group'; Case = 'whitespace'; Value = '  ' }
        @{ Type = 'Group'; Case = 'an empty list'; Value = @() }
        @{ Type = 'Tenant'; Case = 'empty'; Value = '' }
    ) {
        $Selector = [pscustomobject]@{ type = $Type; value = $Value; label = 'Empty' }
        { Test-CIPPAccess -Request (New-SelectorRequest -Selector $Selector) } | Should -Throw
    }

    It 'denies an empty selector named alongside a granted group' {
        $Selectors = @(
            [pscustomobject]@{ type = 'Group'; value = 'group-allowed'; label = 'Allowed Group' }
            [pscustomobject]@{ type = 'Group'; value = ''; label = 'Empty' }
        )
        { Test-CIPPAccess -Request (New-SelectorRequest -Selector $Selectors) } | Should -Throw
    }
}

# A role allowed 'all tenants except the partner tenant' may see a group holding a tenant it reaches, but a group is
# authorized by identity, so it still cannot act on one, and reading through one never reaches the blocked tenant.
Describe 'Test-CIPPAccess tenant groups for a role allowed all tenants except one' {
    BeforeAll {
        $script:CIPPFunctionPermissions['Invoke-AddScriptedAlert'] = @{ Role = 'CIPP.Alert.ReadWrite'; Functionality = 'Entrypoint' }
        $script:CIPPFunctionPermissions['Invoke-ListUsers'] = @{ Role = 'Identity.User.Read'; Functionality = 'Entrypoint,TenantGroup' }
        $script:CIPPFunctionPermissions['Invoke-ExecCIPPDBCache'] = @{ Role = 'CIPP.Core.ReadWrite'; Functionality = 'Entrypoint,TenantGroup' }
        $script:ExceptRole = @{ AllowedTenants = @('AllTenants'); BlockedTenants = @('t-blocked'); BlockTenantGroups = $false }

        function New-ExceptRequest {
            param([string]$Endpoint = 'AddScriptedAlert', $Query = @{}, $Body = @{})
            $Request = New-GroupRequest -RequestedGroupId 'unused'
            $Request.Params = @{ CIPPEndpoint = $Endpoint }
            $Request.Query = $Query
            $Request.Body = $Body
            $Request
        }
        function New-Selector($Type, $Value) { [pscustomobject]@{ type = $Type; value = $Value; label = $Value } }
    }

    BeforeEach {
        Mock -CommandName Get-CippApiClient -MockWith { [pscustomobject]@{ AppName = 'TestApp'; Role = @('exceptrole'); IPRange = @('Any') } }
        Mock -CommandName Get-CIPPRolePermissions -MockWith {
            [pscustomobject]@{
                Role              = 'exceptrole'
                Permissions       = @('CIPP.Alert.ReadWrite', 'Identity.User.Read', 'CIPP.Core.ReadWrite')
                AllowedTenants    = $script:ExceptRole.AllowedTenants
                BlockedTenants    = $script:ExceptRole.BlockedTenants
                BlockedEndpoints  = @()
                BlockTenantGroups = $script:ExceptRole.BlockTenantGroups
            }
        }
        Mock -CommandName Get-CippAccessScopeRule -MockWith {
            [pscustomobject]@{ Role = 'exceptrole'; Permissions = @('CIPP.Alert.ReadWrite', 'Identity.User.Read'); Unrestricted = $false; AllowAllTenants = $true; AllowedTenants = @(); BlockedTenants = @('t-blocked'); AllowedGroups = @(); BlockedEndpoints = @() }
        }
        Mock -CommandName Get-Tenants -MockWith {
            [pscustomobject]@{ customerId = 't-allowed'; defaultDomainName = 'allowed.example' }
            [pscustomobject]@{ customerId = 't-blocked'; defaultDomainName = 'partner.example' }
        }
        Mock -CommandName Expand-CIPPTenantGroups -MockWith {
            switch ($TenantFilter[0].value) {
                'g-mixed' { 't-allowed', 't-blocked' | ForEach-Object { [pscustomobject]@{ addedFields = [pscustomobject]@{ customerId = $_ } } } }
                'g-allowed' { [pscustomobject]@{ addedFields = [pscustomobject]@{ customerId = 't-allowed' } } }
                'g-blocked' { [pscustomobject]@{ addedFields = [pscustomobject]@{ customerId = 't-blocked' } } }
            }
        }
        function Get-TenantGroups { param($GroupId) [pscustomobject]@{ Id = $GroupId; Name = $GroupId } }
    }

    It 'narrows a read through the mixed group to the reachable tenant' {
        @(Test-CIPPAccess -Request (New-ExceptRequest -Endpoint 'ListUsers' -Query @{ tenantGroup = 'g-mixed' }) -TenantList) | Should -Be @('t-allowed')
    }

    AfterEach { $script:ExceptRole = @{ AllowedTenants = @('AllTenants'); BlockedTenants = @('t-blocked'); BlockTenantGroups = $false } }

    It 'views through <Case> narrowed to the reachable tenant' -ForEach @(
        @{ Case = 'the mixed group'; Group = 'g-mixed' }
        @{ Case = 'a group of reachable tenants only'; Group = 'g-allowed' }
    ) {
        $Request = New-ExceptRequest -Endpoint 'ListUsers' -Query @{ tenantGroup = $Group }
        Test-CIPPAccess -Request $Request | Should -BeTrue
        @(Test-CIPPAccess -Request $Request -TenantList) | Should -Be @('t-allowed')
    }

    It 'refuses a view through a group of blocked tenants only' {
        { Test-CIPPAccess -Request (New-ExceptRequest -Endpoint 'ListUsers' -Query @{ tenantGroup = 'g-blocked' }) } | Should -Throw -ExpectedMessage "Your roles don't include the tenant group*"
    }

    It 'refuses a change through a group it can view' {
        { Test-CIPPAccess -Request (New-ExceptRequest -Endpoint 'ExecCIPPDBCache' -Query @{ tenantGroup = 'g-allowed' }) } | Should -Throw -ExpectedMessage "Your roles don't include the tenant group*"
    }

    It 'refuses a view through a group when the role blocks tenant groups in the selector' {
        $script:ExceptRole.BlockTenantGroups = $true
        { Test-CIPPAccess -Request (New-ExceptRequest -Endpoint 'ListUsers' -Query @{ tenantGroup = 'g-allowed' }) } | Should -Throw -ExpectedMessage "Your roles don't allow viewing a tenant group*"
    }

    It 'leaves a role with explicit tenants as before: <Case>' -ForEach @(
        @{ Case = 'an ungranted group is refused'; Allowed = @('t-allowed'); Group = 'g-allowed'; Allow = $false }
        @{ Case = 'a granted group is viewable'; Allowed = @([pscustomobject]@{ type = 'Group'; value = 'g-allowed'; label = 'g-allowed' }); Group = 'g-allowed'; Allow = $true }
        @{ Case = 'a granted group with a blocked member is refused'; Allowed = @([pscustomobject]@{ type = 'Group'; value = 'g-mixed'; label = 'g-mixed' }); Group = 'g-mixed'; Allow = $false }
    ) {
        $script:ExceptRole = @{ AllowedTenants = $Allowed; BlockedTenants = @('t-blocked'); BlockTenantGroups = $false }
        $Request = New-ExceptRequest -Endpoint 'ListUsers' -Query @{ tenantGroup = $Group }
        if ($Allow) { Test-CIPPAccess -Request $Request | Should -BeTrue } else { { Test-CIPPAccess -Request $Request } | Should -Throw }
    }

    It 'refuses an alert targeting <Case>' -ForEach @(
        @{ Case = 'the mixed group'; Targets = @(, @('Group', 'g-mixed')); Message = "Your roles don't include the tenant group*" }
        @{ Case = 'a group of reachable tenants it was never granted'; Targets = @(, @('Group', 'g-allowed')); Message = "Your roles don't include the tenant group*" }
        @{ Case = 'a reachable tenant and the mixed group'; Targets = @(@('Tenant', 'allowed.example'), @('Group', 'g-mixed')); Message = "Your roles don't include the tenant group*" }
        @{ Case = 'the blocked tenant'; Targets = @(, @('Tenant', 'partner.example')); Message = "Your role 'exceptrole' excludes partner.example." }
        @{ Case = 'all tenants'; Targets = @(, @('Tenant', 'AllTenants')); Message = "Your roles don't allow this on all tenants at once*" }
    ) {
        $Selectors = @(foreach ($Target in $Targets) { New-Selector $Target[0] $Target[1] })
        { Test-CIPPAccess -Request (New-ExceptRequest -Body @{ tenantFilter = $Selectors }) } | Should -Throw -ExpectedMessage $Message
    }

    It 'allows an alert targeting a reachable tenant' {
        Test-CIPPAccess -Request (New-ExceptRequest -Body @{ tenantFilter = @(New-Selector 'Tenant' 'allowed.example') }) | Should -BeTrue
    }
}
