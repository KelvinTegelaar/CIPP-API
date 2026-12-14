BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function Expand-CIPPTenantGroups { param($TenantFilter) }
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Resolve-CippRoleTenantEntry.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Expand-CippScopeTenantItem.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    $script:TenantList = @([pscustomobject]@{ customerId = 'tenant-2'; defaultDomainName = 't2.example.com'; initialDomainName = 't2.onmicrosoft.com'; displayName = 'T2' })
}

Describe 'Resolve-CippRoleTenantEntry' {
    It 'shows a stored <Name> as its tenant' -ForEach @(
        @{ Name = 'customerId'; Entry = 'tenant-2' }
        @{ Name = 'domain'; Entry = 't2.example.com' }
        @{ Name = 'tenant object'; Entry = [pscustomobject]@{ type = 'Tenant'; value = 't2.example.com'; addedFields = [pscustomobject]@{ customerId = 'tenant-2' } } }
        @{ Name = 'tenant object without addedFields'; Entry = [pscustomobject]@{ type = 'Tenant'; value = 't2.example.com' } }
    ) {
        $Shown = Resolve-CippRoleTenantEntry -Entry $Entry -TenantList $script:TenantList
        $Shown.value | Should -Be 't2.example.com'
        $Shown.label | Should -Be 'T2 (t2.example.com)'
        $Shown.addedFields.customerId | Should -Be 'tenant-2'
        $Shown.Unresolved | Should -BeNullOrEmpty
    }

    It 'marks only a truly unknown id as not found' {
        $Shown = Resolve-CippRoleTenantEntry -Entry '99999999-9999-9999-9999-999999999999' -TenantList $script:TenantList
        $Shown.label | Should -Be '99999999-9999-9999-9999-999999999999 (tenant not found)'
        $Shown.Unresolved | Should -BeTrue
    }

    It 'passes groups and AllTenants through' {
        (Resolve-CippRoleTenantEntry -Entry 'AllTenants' -TenantList $script:TenantList) | Should -Be 'AllTenants'
        $Group = Resolve-CippRoleTenantEntry -Entry ([pscustomobject]@{ type = 'Group'; value = 'g1'; label = 'G1' }) -TenantList $script:TenantList
        $Group.type | Should -Be 'Group'
        $Group.value | Should -Be 'g1'
    }
}
