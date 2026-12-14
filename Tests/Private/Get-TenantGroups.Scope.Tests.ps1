BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Get-Tenants { param([switch]$IncludeErrors, $TenantFilter) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/TenantGroups/Get-TenantGroups.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/TenantGroups/Expand-CIPPTenantGroups.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Baselines/Get-CIPPBaselineOutOfScopeAssignment.ps1')
    function Get-CIPPTenantLookup { @{ 'allowed.example' = [pscustomobject]@{ customerId = 't-allowed' }; 'partner.example' = [pscustomobject]@{ customerId = 't-blocked' } } }

    function Set-Scope($Groups, $Tenants, $ByTenant) {
        $script:CippAllowedGroupsStorage = [pscustomobject]@{ Value = $Groups }
        $script:CippAllowedTenantsStorage = [pscustomobject]@{ Value = $Tenants }
        $script:CippGroupsVisibleByTenantStorage = [pscustomobject]@{ Value = $ByTenant }
    }
}

Describe 'Get-TenantGroups request group scope' {
    BeforeEach {
        $script:TenantGroupsCache = $null
        $script:TenantGroupsResultCache = $null
        Mock Get-CIPPAzDataTableEntity {
            if ($TableName -eq 'TenantGroups') {
                [pscustomobject]@{ RowKey = 'g1'; Name = 'One' }
                [pscustomobject]@{ RowKey = 'g2'; Name = 'Two' }
            } else {
                [pscustomobject]@{ GroupId = 'g1'; customerId = 't1' }
            }
        }
        Mock Get-Tenants { [pscustomobject]@{ customerId = 't1'; displayName = 'T1'; defaultDomainName = 't1.example' } }
    }
    AfterAll { $script:CippAllowedGroupsStorage = $null }

    It '<Caller> sees <Expect>' -ForEach @(
        @{ Caller = 'an unscoped caller'; Scope = $null; Expect = @('One', 'Two') }
        @{ Caller = 'a caller granted g1'; Scope = @('g1'); Expect = @('One') }
        @{ Caller = 'a caller granted no groups'; Scope = @(); Expect = @() }
    ) {
        $script:CippAllowedGroupsStorage = [pscustomobject]@{ Value = $Scope }
        @(Get-TenantGroups).Name | Should -Be $Expect
    }

    It 'does not answer a group outside the scope from a result cached under a wider scope' {
        $script:CippAllowedGroupsStorage = [pscustomobject]@{ Value = $null }
        (Get-TenantGroups -GroupId 'g2').Name | Should -Be 'Two'
        $script:CippAllowedGroupsStorage = [pscustomobject]@{ Value = @('g1') }
        Get-TenantGroups -GroupId 'g2' | Should -BeNullOrEmpty
    }

    It 'does not answer a list for <Second> from a result cached for <First>' -ForEach @(
        @{ First = 'an unscoped caller'; FirstScope = $null; Second = 'a caller granted g1'; SecondScope = @('g1'); Expect = @('One') }
        @{ First = 'a caller granted g1'; FirstScope = @('g1'); Second = 'an unscoped caller'; SecondScope = $null; Expect = @('One', 'Two') }
    ) {
        $script:CippAllowedGroupsStorage = [pscustomobject]@{ Value = $FirstScope }
        $null = Get-TenantGroups
        $script:CippAllowedGroupsStorage = [pscustomobject]@{ Value = $SecondScope }
        @(Get-TenantGroups).Name | Should -Be $Expect
    }
}

# A role allowed 'all tenants except the partner tenant' reaches tenants, not groups. It sees a group holding a
# tenant it reaches, listing only those members, and still cannot target the group.
Describe 'Get-TenantGroups for a role that reaches all tenants except a blocked one' {
    BeforeEach {
        $script:TenantGroupsCache = $null
        $script:TenantGroupsResultCache = $null
        Mock Get-CIPPAzDataTableEntity {
            if ($TableName -eq 'TenantGroups') {
                [pscustomobject]@{ RowKey = 'g-mixed'; Name = 'Mixed' }
                [pscustomobject]@{ RowKey = 'g-blocked'; Name = 'Blocked only' }
                [pscustomobject]@{ RowKey = 'g-allowed'; Name = 'Allowed only' }
            } else {
                [pscustomobject]@{ GroupId = 'g-mixed'; customerId = 't-allowed' }
                [pscustomobject]@{ GroupId = 'g-mixed'; customerId = 't-blocked' }
                [pscustomobject]@{ GroupId = 'g-blocked'; customerId = 't-blocked' }
                [pscustomobject]@{ GroupId = 'g-allowed'; customerId = 't-allowed' }
            }
        }
        Mock Get-Tenants {
            [pscustomobject]@{ customerId = 't-allowed'; displayName = 'Allowed Co'; defaultDomainName = 'allowed.example' }
            [pscustomobject]@{ customerId = 't-blocked'; displayName = 'Partner Co'; defaultDomainName = 'partner.example' }
        }
    }
    AfterAll { Set-Scope $null $null $null }

    It 'lists groups holding a reachable tenant, with only reachable members, and hides groups of blocked tenants only' {
        Set-Scope @() @('t-allowed') $true
        $Groups = @(Get-TenantGroups)
        $Groups.Name | Should -Be @('Allowed only', 'Mixed')
        @($Groups.Where({ $_.Id -eq 'g-mixed' }).Members.customerId) | Should -Be @('t-allowed')
        ConvertTo-Json -InputObject $Groups -Depth 5 | Should -Not -Match 't-blocked|Partner Co|partner\.example'
    }

    It 'answers a lookup of a visible group with reachable members only, and nothing for a group of blocked tenants' {
        Set-Scope @() @('t-allowed') $true
        @((Get-TenantGroups -GroupId 'g-mixed').Members.customerId) | Should -Be @('t-allowed')
        Get-TenantGroups -GroupId 'g-blocked' | Should -BeNullOrEmpty
        @((Expand-CIPPTenantGroups -TenantFilter @([pscustomobject]@{ type = 'Group'; value = 'g-mixed' })).value) | Should -Be @('allowed.example')
    }

    It 'still reports the visible group as out of scope for a baseline assignment' {
        Set-Scope @() @('t-allowed') $true
        Get-CIPPBaselineOutOfScopeAssignment -Assignments @([pscustomobject]@{ label = 'Mixed'; value = 'g-mixed' }, [pscustomobject]@{ label = 'Allowed only'; value = 'g-allowed' }) |
            Should -Be @('Mixed', 'Allowed only')
    }

    It 'shows no groups when the role does not see groups through its tenants (<Case>)' -ForEach @(
        @{ Case = 'flag off, as for a role blocking tenant groups'; ByTenant = $false }
        @{ Case = 'flag unset'; ByTenant = $null }
    ) {
        Set-Scope @() @('t-allowed') $ByTenant
        @(Get-TenantGroups) | Should -BeNullOrEmpty
        Get-TenantGroups -GroupId 'g-mixed' | Should -BeNullOrEmpty
    }

    It 'shows nothing to a caller entitled to no tenants' {
        Set-Scope @() @() $true
        @(Get-TenantGroups) | Should -BeNullOrEmpty
    }

    It 'keeps an explicitly allowed group visible, its members limited to reachable tenants' {
        Set-Scope @('g-blocked') @('t-allowed') $false
        $Groups = @(Get-TenantGroups)
        $Groups.Name | Should -Be @('Blocked only')
        @($Groups[0].Members) | Should -BeNullOrEmpty
    }

    Context 'when the tenant list follows the caller scope' {
        BeforeEach {
            Mock Get-Tenants {
                $Scope = $script:CippAllowedTenantsStorage.Value
                foreach ($Tenant in @(
                        [pscustomobject]@{ customerId = 't-allowed'; displayName = 'Allowed Co'; defaultDomainName = 'allowed.example' }
                        [pscustomobject]@{ customerId = 't-blocked'; displayName = 'Partner Co'; defaultDomainName = 'partner.example' }
                    )) {
                    if (($null -eq $Scope -or $Scope -contains $Tenant.customerId) -and (-not $TenantFilter -or $TenantFilter -eq $Tenant.customerId)) { $Tenant }
                }
            }
        }

        It 'does not keep a result built under a tenant scope for the next caller' {
            Set-Scope @() @('t-allowed') $true
            @((Get-TenantGroups -GroupId 'g-mixed').Members.customerId) | Should -Be @('t-allowed')
            Get-TenantGroups -TenantFilter 't-blocked' | Should -BeNullOrEmpty
            Set-Scope $null $null $null
            @((Get-TenantGroups -GroupId 'g-mixed').Members.customerId | Sort-Object) | Should -Be @('t-allowed', 't-blocked')
            @(Get-TenantGroups -TenantFilter 't-blocked').Name | Should -Be @('Blocked only', 'Mixed')
            Set-Scope @() @('t-allowed') $true
            @((Get-TenantGroups -GroupId 'g-mixed').Members.customerId) | Should -Be @('t-allowed')
        }

        It 'does not keep the group list built for <Caller>' -ForEach @(
            @{ Caller = 'a tenant-limited caller'; ScopeGroups = @(); ScopeTenants = @('t-allowed'); ByTenant = $true; Names = @('Allowed only', 'Mixed') }
            @{ Caller = 'a caller entitled to no tenants'; ScopeGroups = @(); ScopeTenants = @(); ByTenant = $true; Names = @() }
            @{ Caller = 'a caller viewing through a tenant group'; ScopeGroups = $null; ScopeTenants = @('t-allowed'); ByTenant = $false; Names = @('Allowed only', 'Blocked only', 'Mixed') }
        ) {
            Set-Scope $ScopeGroups $ScopeTenants $ByTenant
            $Seen = @(Get-TenantGroups)
            $Seen.Name | Should -Be $Names
            $Seen.Members.customerId | Should -Not -Contain 't-blocked'
            Set-Scope $null $null $null
            @(@(Get-TenantGroups).Where({ $_.Id -eq 'g-mixed' }).Members.customerId | Sort-Object) | Should -Be @('t-allowed', 't-blocked')
        }

        It 'does not keep a rebuild made under a tenant scope over a full result' {
            Set-Scope $null $null $null
            $null = Get-TenantGroups
            Set-Scope @() @('t-allowed') $true
            @(@(Get-TenantGroups -SkipCache).Where({ $_.Id -eq 'g-mixed' }).Members.customerId) | Should -Be @('t-allowed')
            Set-Scope $null $null $null
            @(@(Get-TenantGroups).Where({ $_.Id -eq 'g-mixed' }).Members.customerId | Sort-Object) | Should -Be @('t-allowed', 't-blocked')
        }
    }

    It 'never serves a <First> result to a <Second> caller from the result cache' -ForEach @(
        @{ First = 'wide'; Second = 'narrow' }
        @{ First = 'narrow'; Second = 'wide' }
    ) {
        $Callers = @{
            wide   = @{ Enter = { Set-Scope $null $null $null }; Names = @('Allowed only', 'Blocked only', 'Mixed'); Mixed = @('t-allowed', 't-blocked') }
            narrow = @{ Enter = { Set-Scope @() @('t-allowed') $true }; Names = @('Allowed only', 'Mixed'); Mixed = @('t-allowed') }
        }
        foreach ($Caller in @($First, $Second, $First)) {
            & $Callers[$Caller].Enter
            $Groups = @(Get-TenantGroups)
            $Groups.Name | Should -Be $Callers[$Caller].Names
            @($Groups.Where({ $_.Id -eq 'g-mixed' }).Members.customerId | Sort-Object) | Should -Be $Callers[$Caller].Mixed
            @((Get-TenantGroups -GroupId 'g-mixed').Members.customerId | Sort-Object) | Should -Be $Callers[$Caller].Mixed
            # The narrow caller gets copies: decorating them must not reach the cached groups others are served
            if ($Caller -eq 'narrow') { foreach ($Group in $Groups) { $Group | Add-Member -NotePropertyName Usage -NotePropertyValue 'narrow' -Force } }
            if ($Caller -eq 'wide') { $Groups.Usage | Should -Not -Contain 'narrow' }
        }
        Should -Invoke Get-CIPPAzDataTableEntity -Times 2 -Exactly
    }
}
