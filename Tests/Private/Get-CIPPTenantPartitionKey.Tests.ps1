BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantPartitionKey.ps1')
    function Get-Tenants { param([switch]$IncludeErrors) }
    $script:Tenant = [pscustomobject]@{ customerId = '11111111-1111-1111-1111-111111111111'; defaultDomainName = 'contoso.com'; initialDomainName = 'contoso.onmicrosoft.com' }
}

Describe 'Get-CIPPTenantPartitionKey' {
    It 'writes under the customerId and reads it first, then the domains, without duplicates' -ForEach @(
        @{ Value = 'contoso.com' }
        @{ Value = 'contoso.onmicrosoft.com' }
        @{ Value = '11111111-1111-1111-1111-111111111111' }
    ) {
        $Keys = Get-CIPPTenantPartitionKey -TenantFilter $Value -Lookup (Get-CIPPTenantLookup -Tenants @($script:Tenant))
        $Keys.Primary | Should -Be '11111111-1111-1111-1111-111111111111'
        $Keys.All | Should -Be @('11111111-1111-1111-1111-111111111111', 'contoso.com', 'contoso.onmicrosoft.com')
        $Keys.Tenant.defaultDomainName | Should -Be 'contoso.com'
    }

    It 'falls back to the value passed in for a tenant it cannot resolve' {
        $Keys = Get-CIPPTenantPartitionKey -TenantFilter 'gone.com' -Lookup @{}
        $Keys.Primary | Should -Be 'gone.com'
        $Keys.All | Should -Be @('gone.com')
    }

    It 'builds the lookup itself when none is passed' {
        Mock Get-Tenants { $script:Tenant }
        (Get-CIPPTenantPartitionKey -TenantFilter 'contoso.com').Primary | Should -Be '11111111-1111-1111-1111-111111111111'
        Should -Invoke Get-Tenants -Times 1 -Exactly
    }
}
