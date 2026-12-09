BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($Filter, $Property, $TableName) }
    function Get-Tenants { [CmdletBinding()] param([switch]$IncludeErrors) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/AsyncDeployment/Test-CIPPAsyncDeploymentOwner.ps1')

    $script:Tenants = @(
        [pscustomobject]@{ customerId = 'c0c0c0c0-0000-4000-8000-000000000001'; defaultDomainName = 'contoso.com' }
        [pscustomobject]@{ customerId = '0e0e0e0e-0000-4000-8000-000000000002'; defaultDomainName = 'other.com' }
    )
}

Describe 'Test-CIPPAsyncDeploymentOwner' {
    BeforeEach {
        $script:Rows = @()
        Mock Get-Tenants { $script:Tenants }
        Mock Get-CIPPAzDataTableEntity { foreach ($Row in $script:Rows) { [pscustomobject]$Row } }
    }

    It 'accepts a job id that holds <Case>' -ForEach @(
        @{ Case = 'no rows yet'; Tenant = 'contoso.com'; Held = @() }
        @{ Case = 'rows of this kind and tenant'; Tenant = 'contoso.com'; Held = @(@{ Source = 'Offboarding'; TenantFilter = 'contoso.com' }, @{ Source = 'Offboarding'; TenantFilter = 'contoso.com' }) }
        @{ Case = 'rows stored with the tenant id when the job has the domain'; Tenant = 'contoso.com'; Held = @(@{ Source = 'Offboarding'; TenantFilter = 'c0c0c0c0-0000-4000-8000-000000000001' }) }
        @{ Case = 'rows stored with the domain when the job has the tenant id'; Tenant = 'c0c0c0c0-0000-4000-8000-000000000001'; Held = @(@{ Source = 'Offboarding'; TenantFilter = 'contoso.com' }) }
        @{ Case = 'rows of a tenant the tenant list does not know, stored as the same text'; Tenant = 'gone.example'; Held = @(@{ Source = 'Offboarding'; TenantFilter = 'gone.example' }) }
    ) {
        $script:Rows = $Held

        Test-CIPPAsyncDeploymentOwner -JobId 'job-1' -Source 'Offboarding' -TenantFilter $Tenant | Should -BeTrue
    }

    It 'refuses a job id that holds <Case>' -ForEach @(
        @{ Case = 'a row of this tenant and a row of another tenant'; Held = @(@{ Source = 'Offboarding'; TenantFilter = 'contoso.com' }, @{ Source = 'Offboarding'; TenantFilter = 'other.com' }) }
        @{ Case = 'a row of this tenant and a row of another kind of job'; Held = @(@{ Source = 'Offboarding'; TenantFilter = 'contoso.com' }, @{ Source = 'Onboarding'; TenantFilter = 'contoso.com' }) }
        @{ Case = 'another tenant''s rows stored with its tenant id'; Held = @(@{ Source = 'Offboarding'; TenantFilter = '0e0e0e0e-0000-4000-8000-000000000002' }) }
        @{ Case = 'a row with no tenant'; Held = @(@{ Source = 'Offboarding'; TenantFilter = '' }) }
    ) {
        $script:Rows = $Held

        Test-CIPPAsyncDeploymentOwner -JobId 'job-1' -Source 'Offboarding' -TenantFilter 'contoso.com' | Should -BeFalse
    }

    It 'refuses the job id, and does not throw, when <Case>' -ForEach @(
        @{ Case = 'the rows cannot be read'; Failing = 'Get-CIPPAzDataTableEntity' }
        @{ Case = 'the tenant list cannot be read'; Failing = 'Get-Tenants' }
    ) {
        Mock $Failing { Write-Error 'Storage 503' }
        $ErrorActionPreference = 'Continue'

        Test-CIPPAsyncDeploymentOwner -JobId 'job-1' -Source 'Offboarding' -TenantFilter 'contoso.com' | Should -BeFalse
    }

    It 'reads the rows of a job id that holds an apostrophe' {
        $null = Test-CIPPAsyncDeploymentOwner -JobId "pat's job" -Source 'Offboarding' -TenantFilter 'contoso.com'

        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Filter -eq "PartitionKey eq 'pat''s job'" }
    }

    It 'uses the tenant list it is handed instead of reading one' {
        $script:Rows = @(@{ Source = 'Offboarding'; TenantFilter = 'c0c0c0c0-0000-4000-8000-000000000001' })

        Test-CIPPAsyncDeploymentOwner -JobId 'job-1' -Source 'Offboarding' -TenantFilter 'contoso.com' -TenantLookup (Get-CIPPTenantLookup -Tenants $script:Tenants) | Should -BeTrue

        Should -Invoke Get-Tenants -Times 0 -Exactly
    }
}
