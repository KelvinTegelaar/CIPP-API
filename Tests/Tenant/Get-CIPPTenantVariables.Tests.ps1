BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CIPPTenantVariables.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName
    . $FunctionPath

    function Get-CIPPTable { param($tablename) @{ TableName = $tablename } }
    # Like the real helper, a failed read is a non-terminating error unless the caller asks for Stop.
    function Get-CIPPAzDataTableEntity {
        [CmdletBinding()]
        param($TableName, $Filter)
        if ($script:FailFilter -and $Filter -like $script:FailFilter) { Write-Error 'table unavailable'; return }
        $script:Rows[$Filter]
    }
    function Get-Tenants {
        [CmdletBinding()]
        param($TenantFilter)
        $script:Tenant
    }
}

Describe 'Get-CIPPTenantVariables' {
    BeforeEach {
        $script:FailFilter = $null
        $script:Tenant = [pscustomobject]@{ customerId = 'c1'; defaultDomainName = 'one.com' }
        $script:Rows = @{
            "PartitionKey eq 'AllTenants'" = @(
                [pscustomobject]@{ RowKey = 'shared'; Value = 'global' }
                [pscustomobject]@{ RowKey = 'onlyglobal'; Value = 'g' }
            )
            "PartitionKey eq 'c1'"         = @([pscustomobject]@{ RowKey = 'shared'; Value = 'tenant' })
        }
    }

    It 'returns global variables with the tenant value winning' {
        $Result = Get-CIPPTenantVariables -TenantFilter 'c1' -IncludeGlobal

        $Result['shared'].Value | Should -Be 'tenant'
        $Result['shared'].Scope | Should -Be 'Tenant'
        $Result['onlyglobal'].Value | Should -Be 'g'
    }

    It 'falls back to rows keyed by the default domain' {
        $script:Rows = @{ "PartitionKey eq 'one.com'" = @([pscustomobject]@{ RowKey = 'legacy'; Value = 'x' }) }

        (Get-CIPPTenantVariables -TenantFilter 'c1')['legacy'].Value | Should -Be 'x'
    }

    It 'returns an empty map for a tenant without variables' {
        $script:Rows = @{}

        (Get-CIPPTenantVariables -TenantFilter 'c1' -IncludeGlobal).Count | Should -Be 0
    }

    It 'throws when the <Name> read fails' -ForEach @(
        @{ Name = 'global'; Filter = "*'AllTenants'" }
        @{ Name = 'tenant'; Filter = "*'c1'" }
    ) {
        $script:FailFilter = $Filter

        { Get-CIPPTenantVariables -TenantFilter 'c1' -IncludeGlobal } | Should -Throw '*table unavailable*'
    }

    It 'throws when the tenant is not found' {
        $script:Tenant = $null

        { Get-CIPPTenantVariables -TenantFilter 'gone' } | Should -Throw '*Tenant not found*'
    }
}
