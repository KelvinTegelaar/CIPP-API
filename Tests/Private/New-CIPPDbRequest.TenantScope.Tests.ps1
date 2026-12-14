# New-CIPPDbRequest keeps a per-worker cache of resolved tenants that every request on the worker shares.
# A hit must never let a tenant-scoped caller read a tenant another caller resolved.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Write-LogMessage { param($API, $tenant, $message, $sev) }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) $Value }
    function Get-Tenants {
        param($TenantFilter)
        foreach ($Tenant in $script:Tenants) {
            if ($null -ne $script:CippAllowedTenantsStorage.Value -and $script:CippAllowedTenantsStorage.Value -notcontains $Tenant.customerId) { continue }
            if ($TenantFilter -in @($Tenant.customerId, $Tenant.defaultDomainName)) { $Tenant }
        }
    }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/New-CIPPDbRequest.ps1')

    $script:Tenants = @(
        [pscustomobject]@{ customerId = 'victim-id'; defaultDomainName = 'victim.com' }
        [pscustomobject]@{ customerId = 'own-id'; defaultDomainName = 'own.com' }
    )
}

Describe 'New-CIPPDbRequest tenant cache' {
    BeforeEach {
        $script:CippAllowedTenantsStorage = [System.Threading.AsyncLocal[object]]::new()
        $script:CIPPDbRequestTenantCache = @{}
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ Data = '{"value":"cached row"}' } }
        # An unrestricted request on the same worker resolves the tenant first
        $null = New-CIPPDbRequest -TenantFilter 'victim.com' -Type 'LicenseOverview'
    }

    It 'does not serve a cached tenant to a caller scoped away from it' {
        $script:CippAllowedTenantsStorage.Value = @('own-id')
        { New-CIPPDbRequest -TenantFilter 'victim.com' -Type 'LicenseOverview' } | Should -Throw "*not found*"
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly
    }

    It 'does not serve a cached tenant to a caller scoped to no tenants' {
        $script:CippAllowedTenantsStorage.Value = @()
        { New-CIPPDbRequest -TenantFilter 'victim.com' -Type 'LicenseOverview' } | Should -Throw "*not found*"
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly
    }

    It 'still serves a cached tenant to a caller allowed that tenant' {
        $script:CippAllowedTenantsStorage.Value = @('victim-id')
        (New-CIPPDbRequest -TenantFilter 'victim.com' -Type 'LicenseOverview').value | Should -Be 'cached row'
    }
}
