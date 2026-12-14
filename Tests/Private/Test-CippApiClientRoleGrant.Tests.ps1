# Pester tests for Test-CippApiClientRoleGrant: permission subset, tenant reach and endpoint blocks.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CippAllowedPermissions { param($UserRoles) }
    function Get-CIPPRolePermissions { param($RoleName) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Test-CippApiClientRoleGrant.ps1')

    $script:Permissions = @{
        readonly       = @('A.Read', 'CIPP.Extension.Read')
        editor         = @('A.Read', 'A.ReadWrite', 'CIPP.Extension.Read', 'CIPP.Extension.ReadWrite')
        admin          = @('A.Read', 'A.ReadWrite', 'CIPP.Extension.Read', 'CIPP.Extension.ReadWrite', 'CIPP.AppSettings.ReadWrite')
        'tenant-one'   = @('A.Read', 'A.ReadWrite', 'CIPP.Extension.Read', 'CIPP.Extension.ReadWrite')
        'tenant-read'  = @('A.Read')
        'api-manager'  = @('CIPP.Extension.Read', 'CIPP.Extension.ReadWrite')
        'helpdesk-a'   = @('A.Read', 'A.ReadWrite')
        'helpdesk-all' = @('A.Read', 'A.ReadWrite')
        'blockedtech'  = @('A.Read', 'A.ReadWrite', 'CIPP.Extension.Read', 'CIPP.Extension.ReadWrite')
    }
}

Describe 'Test-CippApiClientRoleGrant' {
    BeforeEach {
        $script:CippAccessUserContext = [pscustomobject]@{ User = 'tech@example.com'; Roles = @('tenant-one') }
        $script:Limits = @{
            'tenant-one'  = @{ AllowedTenants = @('tenant-1') }
            'helpdesk-a'  = @{ AllowedTenants = @('tenant-a') }
            'blockedtech' = @{ BlockedEndpoints = @('ExecJITAdmin') }
        }
        Mock Get-CIPPRolePermissions {
            $Stored = @{ Role = $RoleName; AllowedTenants = @('AllTenants'); BlockedTenants = @(); BlockedEndpoints = @(); BlockAllTenants = $false; BlockTenantGroups = $false }
            foreach ($Key in $script:Limits[$RoleName].Keys) { $Stored[$Key] = $script:Limits[$RoleName][$Key] }
            [pscustomobject]$Stored
        }
        Mock Get-CippAllowedPermissions {
            $Set = [System.Collections.Generic.HashSet[string]]::new()
            foreach ($Role in $UserRoles) { foreach ($Permission in $script:Permissions[$Role]) { $null = $Set.Add($Permission) } }
            @($Set)
        }
    }

    Context 'a caller limited to some tenants' {
        It 'cannot assign the built-in <_> role, which has no tenant limit' -ForEach @('readonly', 'editor') {
            (Test-CippApiClientRoleGrant -Role $_).Allowed | Should -BeFalse
        }

        It 'cannot assign a built-in role it holds alongside its custom role' {
            $script:CippAccessUserContext.Roles = @('editor', 'tenant-one')
            (Test-CippApiClientRoleGrant -Role 'editor').Allowed | Should -BeFalse
        }

        It 'cannot assign another custom role, even one with fewer permissions' {
            (Test-CippApiClientRoleGrant -Role 'tenant-read').Allowed | Should -BeFalse
        }

        It 'cannot manage a client that has no role' {
            (Test-CippApiClientRoleGrant -Role '').Allowed | Should -BeFalse
        }

        It 'can assign its own custom role' {
            (Test-CippApiClientRoleGrant -Role 'tenant-one').Allowed | Should -BeTrue
        }

        It 'is refused when the limits of its roles cannot be resolved' {
            Mock Get-CIPPRolePermissions { throw 'boom' }
            (Test-CippApiClientRoleGrant -Role 'tenant-one').Allowed | Should -BeFalse
        }

        It 'is held to its own role when it calls as an API client' {
            $script:CippAccessUserContext = [pscustomobject]@{ User = 'client (1.2.3.4)'; Roles = @('tenant-one') }
            (Test-CippApiClientRoleGrant -Role 'readonly').Allowed | Should -BeFalse
            (Test-CippApiClientRoleGrant -Role 'tenant-one').Allowed | Should -BeTrue
        }

        It 'is refused when no roles were resolved for the request' -ForEach @(
            @{ Context = $null }
            @{ Context = [pscustomobject]@{ User = 'tech@example.com'; Roles = @() } }
        ) {
            $script:CippAccessUserContext = $Context
            $Result = Test-CippApiClientRoleGrant -Role 'tenant-one'
            $Result.Allowed | Should -BeFalse
            $Result.Message | Should -BeLike 'Unable to determine your roles*'
        }

        Context 'that also holds an all-tenant role' {
            BeforeEach {
                $script:CippAccessUserContext.Roles = @('api-manager', 'helpdesk-a')
            }

            It 'cannot assign <_>, which is not limited to its tenants' -ForEach @('helpdesk-all', 'readonly') {
                (Test-CippApiClientRoleGrant -Role $_).Allowed | Should -BeFalse
            }

            It 'can assign its tenant-limited role' {
                (Test-CippApiClientRoleGrant -Role 'helpdesk-a').Allowed | Should -BeTrue
            }
        }
    }

    Context 'a caller whose role blocks an endpoint' {
        BeforeEach {
            $script:CippAccessUserContext.Roles = @('blockedtech')
        }

        It 'cannot assign <_>, which blocks nothing' -ForEach @('editor', 'helpdesk-all') {
            (Test-CippApiClientRoleGrant -Role $_).Allowed | Should -BeFalse
        }

        It 'can assign its own role' {
            (Test-CippApiClientRoleGrant -Role 'blockedtech').Allowed | Should -BeTrue
        }

        It 'cannot assign another of its roles that lacks the block, and is told which' {
            $script:CippAccessUserContext.Roles = @('blockedtech', 'api-manager')
            $Result = Test-CippApiClientRoleGrant -Role 'api-manager'
            $Result.Allowed | Should -BeFalse
            $Result.Message | Should -BeLike "*'api-manager' does not block ExecJITAdmin*"
            (Test-CippApiClientRoleGrant -Role 'blockedtech').Allowed | Should -BeTrue
        }
    }

    It 'holds a caller whose role sets <_> to its own roles' -ForEach @('BlockAllTenants', 'BlockTenantGroups') {
        $script:CippAccessUserContext.Roles = @('blockedtech')
        $script:Limits['blockedtech'] = @{ $_ = $true }
        (Test-CippApiClientRoleGrant -Role 'readonly').Allowed | Should -BeFalse
        (Test-CippApiClientRoleGrant -Role 'blockedtech').Allowed | Should -BeTrue
    }

    Context 'a caller with access to all tenants' {
        BeforeEach {
            $script:CippAccessUserContext.Roles = @('editor')
        }

        It 'can assign a role within its permissions' {
            (Test-CippApiClientRoleGrant -Role 'readonly').Allowed | Should -BeTrue
            (Test-CippApiClientRoleGrant -Role 'tenant-read').Allowed | Should -BeTrue
        }

        It 'cannot assign a role beyond its permissions' {
            (Test-CippApiClientRoleGrant -Role 'admin').Allowed | Should -BeFalse
        }

        It 'can assign a role within its permissions when its custom roles have no limits' {
            $script:CippAccessUserContext.Roles = @('api-manager', 'helpdesk-all')
            (Test-CippApiClientRoleGrant -Role 'readonly').Allowed | Should -BeTrue
            (Test-CippApiClientRoleGrant -Role 'tenant-read').Allowed | Should -BeTrue
        }

        It 'is not held to its own roles by a role stored with an empty endpoint block' {
            $script:CippAccessUserContext.Roles = @('api-manager', 'helpdesk-all')
            $script:Limits['helpdesk-all'] = @{ BlockedEndpoints = @($null) }
            (Test-CippApiClientRoleGrant -Role 'tenant-read').Allowed | Should -BeTrue
        }

        It 'is checked on permissions only when it is an admin holding a limited custom role' {
            $script:CippAccessUserContext.Roles = @('admin', 'tenant-one')
            (Test-CippApiClientRoleGrant -Role 'editor').Allowed | Should -BeTrue
            Should -Invoke Get-CIPPRolePermissions -Times 0 -Exactly
        }
    }

    It 'lets a superadmin assign anything without a role limit lookup' {
        $script:CippAccessUserContext.Roles = @('superadmin')
        (Test-CippApiClientRoleGrant -Role 'admin').Allowed | Should -BeTrue
        Should -Invoke Get-CIPPRolePermissions -Times 0 -Exactly
    }
}
