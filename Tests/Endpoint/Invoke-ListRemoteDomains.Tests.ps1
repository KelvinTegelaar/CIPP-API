BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') -ErrorAction SilentlyContinue
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function New-ExoRequest { param($tenantid, $cmdlet) }
    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$ByTenant) }
    function Get-CIPPReportPage { param($TenantFilter, $Type, $PageSize, $ContinuationToken, $Report) }
    function Get-NormalizedError { param($Message) $Message }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListRemoteDomains.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function Invoke-Endpoint($Query) {
        Invoke-ListRemoteDomains -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListRemoteDomains' }; Headers = @{}; Query = [pscustomobject]$Query }) -TriggerMetadata $null
    }
    function New-CachedRows($Tenants) {
        $ByTenant = [ordered]@{}
        foreach ($Tenant in $Tenants) {
            $ByTenant[$Tenant] = @([pscustomobject]@{ RowKey = 'ExoRemoteDomain-1'; Data = '{"Name":"Default","DomainName":"*","AutoForwardEnabled":true}' })
        }
        $ByTenant
    }
}

Describe 'Invoke-ListRemoteDomains' {
    BeforeEach {
        Mock New-ExoRequest { @([pscustomobject]@{ Name = 'Default'; DomainName = '*' }) }
        Mock Get-CIPPDbItem { New-CachedRows @('a.com', 'b.com') }
        Mock Get-CIPPReportPage { [pscustomobject]@{ Results = @(); Metadata = @{} } }
    }

    It 'reads a single tenant live from Exchange' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com' }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Count | Should -Be 1
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-RemoteDomain' -and $tenantid -eq 'a.com' }
        Should -Invoke Get-CIPPDbItem -Times 0 -Exactly
    }

    It 'reads All Tenants from the cache and stamps each row with its tenant' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'AllTenants' }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Tenant | Should -Be @('a.com', 'b.com')
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'reads the cache for one tenant when UseReportDB is <Flag>' -ForEach @(@{ Flag = $true }, @{ Flag = 'true' }) {
        Mock Get-CIPPDbItem { New-CachedRows @('a.com') }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; UseReportDB = $Flag }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).DomainName | Should -Be @('*')
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'returns 404 when one tenant has nothing cached' {
        Mock Get-CIPPDbItem { [ordered]@{} }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; UseReportDB = $true }
        $Response.StatusCode | Should -Be 404
        $Response.Body.Results | Should -BeLike '*Sync the report data first*'
    }

    It 'returns an empty list, not 404, when All Tenants has nothing cached' {
        Mock Get-CIPPDbItem { [ordered]@{} }
        $Response = Invoke-Endpoint @{ tenantFilter = 'AllTenants' }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Count | Should -Be 0
    }

    It 'pages the cache when manualPagination is set' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'AllTenants'; manualPagination = 'true'; PageSize = '500'; nextLink = 'token' }
        $Response.StatusCode | Should -Be 200
        $Response.Body.PSObject.Properties.Name | Should -Contain 'Metadata'
        Should -Invoke Get-CIPPReportPage -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoRemoteDomain' -and $PageSize -eq 500 -and $ContinuationToken -eq 'token' }
    }

    It 'returns 500 when Exchange fails' {
        Mock New-ExoRequest { throw 'Exchange said no' }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com' }
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Exchange said no*'
    }
}
