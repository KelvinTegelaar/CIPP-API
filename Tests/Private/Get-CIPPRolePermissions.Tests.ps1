BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter, $Property) }
    function Get-CippHttpPermissions { }
    function Get-CippAccessScopeVersion { 'v1' }
    function Test-CippHttpPermissionUniverse { param($Permissions) $false }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/ConvertTo-CippPermissionRules.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Get-CIPPRolePermissions.ps1')

    $script:Universe = @(
        'CIPP.Core.Read'
        'CIPP.Core.ReadWrite'
        'Identity.User.Read'
        'Identity.User.ReadWrite'
        'Identity.Device.Read'
        'Identity.Device.ReadWrite'
        'Exchange.Mailbox.Read'
        'Exchange.Mailbox.ReadWrite'
        'Tenant.Administration.Read'
        'Tenant.Administration.ReadWrite'
    )
}

Describe 'ConvertTo-CippPermissionRules' {
    It 'converts a flat map to sorted concrete includes, dropping None and duplicates' {
        $Permissions = @{
            IdentityUser   = 'Identity.User.ReadWrite'
            IdentityDevice = 'Identity.Device.None'
            CIPPCore       = 'CIPP.Core.Read'
            Duplicate      = 'CIPP.Core.Read'
        } | ConvertTo-Json

        $Rules = ConvertTo-CippPermissionRules -Permissions $Permissions
        $Rules.Include | Should -Be @('CIPP.Core.Read', 'Identity.User.ReadWrite')
        @($Rules.Exclude).Count | Should -Be 0
    }

    It 'returns empty rules for missing or unparsable input' {
        (ConvertTo-CippPermissionRules -Permissions '').Include | Should -HaveCount 0
        (ConvertTo-CippPermissionRules -Permissions 'not-json{{').Include | Should -HaveCount 0
        (ConvertTo-CippPermissionRules -Permissions $null).Include | Should -HaveCount 0
    }
}

Describe 'Get-CIPPRolePermissions' {
    BeforeEach {
        $script:CippRolePermissionCache = $null
        Mock Get-CippHttpPermissions { $script:Universe }
    }

    It 'expands wildcard rules against the universe, exclude wins' {
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{
                RowKey          = 'helpdesk'
                Permissions     = '{}'
                PermissionRules = '{"Include":["Identity.*.Read"],"Exclude":["Identity.Device.*"]}'
            }
        }

        $Result = Get-CIPPRolePermissions -RoleName 'helpdesk'
        $Result.Permissions | Should -Be @('Identity.User.Read')
        $Result.PermissionRules.Include | Should -Be @('Identity.*.Read')
    }

    It 'handles multi-wildcard patterns' {
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{
                RowKey          = 'mailboxes'
                Permissions     = '{}'
                PermissionRules = '{"Include":["*.Mailbox.*"],"Exclude":[]}'
            }
        }

        (Get-CIPPRolePermissions -RoleName 'mailboxes').Permissions |
            Should -Be @('Exchange.Mailbox.Read', 'Exchange.Mailbox.ReadWrite')
    }

    It 'wildcard roles pick up endpoints added to the universe without a re-save' {
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{
                RowKey          = 'readers'
                Permissions     = '{}'
                PermissionRules = '{"Include":["*.Read"],"Exclude":[]}'
            }
        }

        Mock Get-CippHttpPermissions { $script:Universe + 'NewFeature.Thing.Read' }
        (Get-CIPPRolePermissions -RoleName 'readers').Permissions | Should -Contain 'NewFeature.Thing.Read'
    }

    It 'migrated concrete-string roles stay frozen when the universe grows' {
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{
                RowKey          = 'frozen'
                Permissions     = '{}'
                PermissionRules = '{"Include":["Identity.User.Read"],"Exclude":[]}'
            }
        }

        Mock Get-CippHttpPermissions { $script:Universe + 'NewFeature.Thing.Read' }
        (Get-CIPPRolePermissions -RoleName 'frozen').Permissions | Should -Be @('Identity.User.Read')
    }

    It 'grants the real .Read when a role includes a .ReadWrite the universe never declares' {
        # Some objects only ever ship a .Read endpoint (e.g. Endpoint.Device), yet the role
        # builder still offers a .ReadWrite toggle. A role granted that phantom .ReadWrite must
        # still receive the .Read the endpoints actually check, or it loses all access.
        Mock Get-CippHttpPermissions { @('Endpoint.Device.Read', 'Identity.User.Read', 'Identity.User.ReadWrite') }
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{
                RowKey          = 'devicewriter'
                Permissions     = '{}'
                PermissionRules = '{"Include":["Endpoint.Device.ReadWrite"],"Exclude":[]}'
            }
        }

        (Get-CIPPRolePermissions -RoleName 'devicewriter').Permissions | Should -Be @('Endpoint.Device.Read')
    }

    It 'does not let a .Read include grant the .ReadWrite variant' {
        # The implication is one-way. Read must never widen to ReadWrite.
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{
                RowKey          = 'readeronly'
                Permissions     = '{}'
                PermissionRules = '{"Include":["Identity.User.Read"],"Exclude":[]}'
            }
        }

        (Get-CIPPRolePermissions -RoleName 'readeronly').Permissions | Should -Be @('Identity.User.Read')
    }

    It 'lets an explicit exclude on the .Read win over an implied ReadWrite grant' {
        Mock Get-CippHttpPermissions { @('Endpoint.Device.Read', 'Identity.User.Read') }
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{
                RowKey          = 'excluded'
                Permissions     = '{}'
                PermissionRules = '{"Include":["*.ReadWrite"],"Exclude":["Endpoint.Device.Read"]}'
            }
        }

        (Get-CIPPRolePermissions -RoleName 'excluded').Permissions | Should -Be @('Identity.User.Read')
    }

    Context 'legacy rows without PermissionRules' {
        BeforeEach {
            Mock Get-CIPPAzDataTableEntity {
                [PSCustomObject]@{
                    RowKey      = 'legacy'
                    Permissions = '{"IdentityUser":"Identity.User.ReadWrite","IdentityDevice":"Identity.Device.None","CIPPCore":"CIPP.Core.Read","Stale":"Removed.Endpoint.Read"}'
                }
            }
        }

        It 'synthesizes rules in memory, filters to the universe, and surfaces the implied .Read' {
            $Result = Get-CIPPRolePermissions -RoleName 'legacy'
            # Stored values filtered to the valid universe (Removed.Endpoint.Read dropped, None
            # inert), plus the Identity.User.Read implied by the stored Identity.User.ReadWrite.
            $Result.Permissions | Sort-Object | Should -Be @('CIPP.Core.Read', 'Identity.User.Read', 'Identity.User.ReadWrite')
            $Result.PermissionRules.Include | Should -Contain 'Identity.User.ReadWrite'
            $Result.PermissionRules.Include | Should -Not -Contain 'Identity.Device.None'
        }
    }

    Context 'universe unavailable' {
        It 'falls back to the stored snapshot instead of emptying or over-granting' {
            Mock Get-CippHttpPermissions { throw 'cache offline' }
            Mock Get-CIPPAzDataTableEntity {
                [PSCustomObject]@{
                    RowKey          = 'wildcards'
                    Permissions     = '{"IdentityUser":"Identity.User.Read","IdentityDevice":"Identity.Device.None"}'
                    PermissionRules = '{"Include":["*"],"Exclude":[]}'
                }
            }

            $Result = Get-CIPPRolePermissions -RoleName 'wildcards'
            $Result.Permissions | Should -Be @('Identity.User.Read')
        }

        It 'returns an empty set when there is no snapshot either' {
            Mock Get-CippHttpPermissions { throw 'cache offline' }
            Mock Get-CIPPAzDataTableEntity {
                [PSCustomObject]@{
                    RowKey          = 'rulesonly'
                    Permissions     = ''
                    PermissionRules = '{"Include":["*"],"Exclude":[]}'
                }
            }

            @((Get-CIPPRolePermissions -RoleName 'rulesonly').Permissions).Count | Should -Be 0
        }
    }

    It 'surfaces BlockAllTenants, defaulting to $false when the column is missing' {
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{ RowKey = 'helpdesk'; Permissions = '{}'; PermissionRules = '{"Include":["Identity.*.Read"],"Exclude":[]}' }
        }
        (Get-CIPPRolePermissions -RoleName 'helpdesk').BlockAllTenants | Should -BeExactly $false

        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{ RowKey = 'helpdesk'; Permissions = '{}'; PermissionRules = '{"Include":["Identity.*.Read"],"Exclude":[]}'; BlockAllTenants = $true }
        }
        (Get-CIPPRolePermissions -RoleName 'helpdesk').BlockAllTenants | Should -BeExactly $true
    }

    It 'reads tenant lists stored as a bare single entry or as an array alike' {
        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{ RowKey = 'single'; Permissions = '{}'; PermissionRules = '{"Include":["Identity.*.Read"],"Exclude":[]}'; AllowedTenants = '"AllTenants"'; BlockedTenants = '{"type":"Tenant","value":"t2.example.com"}' }
        }
        $Single = Get-CIPPRolePermissions -RoleName 'single'
        @($Single.AllowedTenants) | Should -Be @('AllTenants')
        @($Single.BlockedTenants).Count | Should -Be 1
        $Single.BlockedTenants[0].value | Should -Be 't2.example.com'

        Mock Get-CIPPAzDataTableEntity {
            [PSCustomObject]@{ RowKey = 'array'; Permissions = '{}'; PermissionRules = '{"Include":["Identity.*.Read"],"Exclude":[]}'; AllowedTenants = '["AllTenants"]'; BlockedTenants = '[]' }
        }
        $Array = Get-CIPPRolePermissions -RoleName 'array'
        @($Array.AllowedTenants) | Should -Be @('AllTenants')
        @($Array.BlockedTenants).Count | Should -Be 0
    }

    It 'throws for an unknown role' {
        Mock Get-CIPPAzDataTableEntity { $null }
        { Get-CIPPRolePermissions -RoleName 'missing' } | Should -Throw '*not found*'
    }

    It 'reads the role <RoleName> and only that role' -ForEach @(
        @{ RoleName = "o'brien admins"; Permission = 'Identity.User.Read' }
        @{ RoleName = "o''brien admins"; Permission = 'CIPP.Core.Read' }
    ) {
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -notmatch "^RowKey eq '(?<Name>(?:[^']|'')*)'$") { throw 'The query condition specified in the request is invalid.' }
            $Name = $Matches.Name.Replace("''", "'")
            if ($Name -ceq "o'brien admins") { [PSCustomObject]@{ RowKey = $Name; Permissions = '{}'; PermissionRules = '{"Include":["Identity.User.Read"],"Exclude":[]}' } }
            if ($Name -ceq "o''brien admins") { [PSCustomObject]@{ RowKey = $Name; Permissions = '{}'; PermissionRules = '{"Include":["CIPP.Core.Read"],"Exclude":[]}' } }
        }

        { $script:Result = Get-CIPPRolePermissions -RoleName $RoleName } | Should -Not -Throw

        $script:Result.Role | Should -BeExactly $RoleName
        $script:Result.Permissions | Should -Be @($Permission)
    }
}

Describe 'Get-CIPPRolePermissions worker memo' {
    BeforeEach {
        $script:CippRolePermissionCache = $null
        $script:Version = 'v1'
        $script:Rules = '{"Include":["Identity.*.Read"],"Exclude":[]}'
        Mock Get-CippHttpPermissions { $script:Universe }
        Mock Get-CippAccessScopeVersion { $script:Version }
        Mock Test-CippHttpPermissionUniverse { $true }
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -cne "RowKey eq 'helpdesk'") { return }
            [PSCustomObject]@{ RowKey = 'helpdesk'; Permissions = '{}'; PermissionRules = $script:Rules; AllowedTenants = '["t1"]' }
        }
    }

    It 'reads the role once and returns the same answer again' {
        $First = Get-CIPPRolePermissions -RoleName 'helpdesk'
        $Second = Get-CIPPRolePermissions -RoleName 'helpdesk'
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly
        ($Second | ConvertTo-Json -Depth 5) | Should -Be ($First | ConvertTo-Json -Depth 5)
        $Second.Permissions | Should -Be @('Identity.User.Read', 'Identity.Device.Read')
    }

    It 'reads the role again once the shared version changes' {
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk'
        $script:Rules = '{"Include":["CIPP.Core.Read"],"Exclude":[]}'
        (Get-CIPPRolePermissions -RoleName 'helpdesk').Permissions | Should -Be @('Identity.User.Read', 'Identity.Device.Read')
        $script:Version = 'v2'
        (Get-CIPPRolePermissions -RoleName 'helpdesk').Permissions | Should -Be @('CIPP.Core.Read')
    }

    It 'reads the role again after the entry expires' {
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk'
        foreach ($Entry in $script:CippRolePermissionCache.Values) { $Entry.Expires = [datetime]::UtcNow.AddSeconds(-1) }
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk'
        Should -Invoke Get-CIPPAzDataTableEntity -Times 2 -Exactly
    }

    It 'hands each caller its own object' {
        $First = Get-CIPPRolePermissions -RoleName 'helpdesk'
        $First.AllowedTenants = @('AllTenants')
        $First.Permissions = @('CIPP.SuperAdmin.ReadWrite')
        $Second = Get-CIPPRolePermissions -RoleName 'helpdesk'
        $Second.AllowedTenants | Should -Be @('t1')
        $Second.Permissions | Should -Be @('Identity.User.Read', 'Identity.Device.Read')
    }

    It 'does not answer for a role name that differs only by case' {
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk'
        { Get-CIPPRolePermissions -RoleName 'HELPDESK' } | Should -Throw '*not found*'
    }

    It 'does not keep an unknown role' {
        { Get-CIPPRolePermissions -RoleName 'nobody' } | Should -Throw
        { Get-CIPPRolePermissions -RoleName 'nobody' } | Should -Throw
        Should -Invoke Get-CIPPAzDataTableEntity -Times 2 -Exactly
    }

    It 'does not keep an expansion made against an incomplete permission list' {
        Mock Test-CippHttpPermissionUniverse { $false }
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk'
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk'
        Should -Invoke Get-CIPPAzDataTableEntity -Times 2 -Exactly
    }

    It 'does not keep the stored snapshot it falls back to when the permission list is unavailable' {
        Mock Get-CippHttpPermissions { throw 'storage down' }
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk' 3>$null
        $null = Get-CIPPRolePermissions -RoleName 'helpdesk' 3>$null
        Should -Invoke Get-CIPPAzDataTableEntity -Times 2 -Exactly
    }
}
