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
    function Get-CIPPReportPage { param($TenantFilter, [string[]]$Type, $PageSize, $ContinuationToken, $Report) }
    function Get-NormalizedError { param($Message) $Message }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListExchangeConnectors.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function Invoke-Endpoint($Query) {
        Invoke-ListExchangeConnectors -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListExchangeConnectors' }; Headers = @{}; Query = [pscustomobject]$Query }) -TriggerMetadata $null
    }
    # What the cache holds per tenant and type: the count row, plus one connector when $Names has one for the type
    function New-CacheRows($Type, $Names) {
        [pscustomobject]@{ RowKey = "$Type-Count" }
        if ($Names[$Type]) { [pscustomobject]@{ RowKey = "$Type-1"; Data = '{{"Name":"{0}","Enabled":true}}' -f $Names[$Type] } }
    }
}

Describe 'Invoke-ListExchangeConnectors' {
    BeforeEach {
        Mock New-ExoRequest { @([pscustomobject]@{ Name = $cmdlet }) }
        Mock Get-CIPPDbItem { New-CacheRows $Type @{ ExoOutboundConnector = 'Out'; ExoInboundConnector = 'In' } }
        Mock Get-CIPPReportPage { [pscustomobject]@{ Results = @(& $Report 'a.com'); Metadata = @{} } }
    }

    It 'reads a single tenant live from Exchange as a bare array with the direction on each row' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com' }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).cippconnectortype | Should -Be @('outbound', 'Inbound')
        Should -Invoke New-ExoRequest -Times 2 -Exactly -ParameterFilter { $tenantid -eq 'a.com' }
        Should -Invoke Get-CIPPDbItem -Times 0 -Exactly
    }

    It 'reads the cache for one tenant when UseReportDB is <Flag>, with the same direction values as live' -ForEach @(@{ Flag = $true }, @{ Flag = 'true' }) {
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; UseReportDB = $Flag }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Name | Should -Be @('Out', 'In')
        @($Response.Body).cippconnectortype | Should -Be @('outbound', 'Inbound')
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'returns an empty list when the tenant was collected and has no connectors' {
        Mock Get-CIPPDbItem { New-CacheRows $Type @{} }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; UseReportDB = $true }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Count | Should -Be 0
    }

    It 'returns 404 when the tenant was never collected<Mode>' -ForEach @(
        @{ Mode = ''; Extra = @{} }
        @{ Mode = ' (paged)'; Extra = @{ manualPagination = 'true' } }
    ) {
        Mock Get-CIPPDbItem { }
        $Response = Invoke-Endpoint (@{ tenantFilter = 'a.com'; UseReportDB = $true } + $Extra)
        $Response.StatusCode | Should -Be 404
        $Response.Body.Results | Should -BeLike '*Sync the report data first*'
    }

    It 'returns 404, not half the list, when only one direction was collected' {
        Mock Get-CIPPDbItem { if ($Type -eq 'ExoOutboundConnector') { New-CacheRows $Type @{ ExoOutboundConnector = 'Out' } } }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; UseReportDB = $true }
        $Response.StatusCode | Should -Be 404
    }

    It 'reads All Tenants from the cache and stamps each row with its tenant' {
        Mock Get-CIPPDbItem {
            $ByTenant = [ordered]@{}
            foreach ($Tenant in 'a.com', 'b.com') { $ByTenant[$Tenant] = @([pscustomobject]@{ RowKey = "$Type-1"; Data = '{"Name":"C"}' }) }
            $ByTenant
        }
        $Response = Invoke-Endpoint @{ tenantFilter = 'AllTenants' }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Tenant | Should -Be @('a.com', 'b.com', 'a.com', 'b.com')
        @($Response.Body).cippconnectortype | Should -Be @('outbound', 'outbound', 'Inbound', 'Inbound')
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'pages both connector caches when manualPagination is set' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'AllTenants'; manualPagination = 'true'; PageSize = '500'; nextLink = 'token' }
        $Response.StatusCode | Should -Be 200
        @($Response.Body.Results).cippconnectortype | Should -Be @('outbound', 'Inbound')
        Should -Invoke Get-CIPPReportPage -Times 1 -Exactly -ParameterFilter {
            ($Type -join ',') -eq 'ExoOutboundConnector,ExoInboundConnector' -and $PageSize -eq 500 -and $ContinuationToken -eq 'token'
        }
    }

    It 'returns 500 when Exchange fails' {
        Mock New-ExoRequest { throw 'Exchange said no' }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com' }
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Exchange said no*'
    }
}
