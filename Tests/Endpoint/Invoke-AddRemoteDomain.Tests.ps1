BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function Set-CIPPRemoteDomain { param($TenantFilter, $Settings, $APIName, $Headers) }
    function Test-CippAccess { param($Request, [switch]$TenantList) }
    function Get-Tenants { param([switch]$IncludeErrors) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippBulkStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-AddRemoteDomain.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function Invoke-Endpoint($Body) {
        Invoke-AddRemoteDomain -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'AddRemoteDomain' }; Headers = @{}; Body = [pscustomobject]$Body }) -TriggerMetadata $null
    }
}

Describe 'Invoke-AddRemoteDomain' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock Test-CippAccess { @('AllTenants') }
        Mock Get-Tenants { @([pscustomobject]@{ customerId = 'id-a'; defaultDomainName = 'a.com' }, [pscustomobject]@{ customerId = 'id-b'; defaultDomainName = 'b.com' }) }
        Mock Set-CIPPRemoteDomain { 'Updated remote domain contoso.com.' }
    }

    It 'requires a domain name' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com' }
        $Response.StatusCode | Should -Be 400
        Should -Invoke Set-CIPPRemoteDomain -Times 0 -Exactly
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'no tenant'; Body = @{ DomainName = 'contoso.com' } }
        @{ Case = 'All Tenants as the tenant'; Body = @{ DomainName = 'contoso.com'; tenantFilter = 'AllTenants' } }
        @{ Case = 'All Tenants among the selected tenants'; Body = @{ DomainName = 'contoso.com'; selectedTenants = @(@{ value = 'a.com' }, @{ value = 'AllTenants' }) } }
    ) {
        (Invoke-Endpoint $Body).StatusCode | Should -Be 400
        Should -Invoke Set-CIPPRemoteDomain -Times 0 -Exactly
    }

    It 'saves to the single tenant in tenantFilter' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; DomainName = 'contoso.com'; AutoForwardEnabled = $false }
        $Response.StatusCode | Should -Be 200
        $Response.Body.Results[0].state | Should -Be 'success'
        Should -Invoke Set-CIPPRemoteDomain -Times 1 -Exactly -ParameterFilter { $TenantFilter -eq 'a.com' -and $Settings.DomainName -eq 'contoso.com' -and $Settings.AutoForwardEnabled -eq $false }
    }

    It 'saves to every selected tenant and reports a partial failure as 207' {
        Mock Set-CIPPRemoteDomain { throw 'Exchange said no' } -ParameterFilter { $TenantFilter -eq 'b.com' }
        $Response = Invoke-Endpoint @{ DomainName = 'contoso.com'; selectedTenants = @(@{ value = 'a.com' }, @{ value = 'b.com' }) }
        $Response.StatusCode | Should -Be 207
        @($Response.Body.Results).state | Should -Be @('success', 'error')
        $Response.Body.Results[1].resultText | Should -BeLike 'b.com*Exchange said no*'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $tenant -eq 'b.com' -and $sev -eq 'Error' }
    }

    It 'returns 500 when every tenant fails' {
        Mock Set-CIPPRemoteDomain { throw 'Exchange said no' }
        (Invoke-Endpoint @{ tenantFilter = 'a.com'; DomainName = 'contoso.com' }).StatusCode | Should -Be 500
    }

    It 'only writes to tenants a restricted caller may manage and reports the refused one' {
        Mock Test-CippAccess { @('id-a') }
        $Response = Invoke-Endpoint @{ DomainName = 'contoso.com'; selectedTenants = @(@{ value = 'a.com' }, @{ value = 'b.com' }) }
        $Response.StatusCode | Should -Be 207
        @($Response.Body.Results).state | Should -Be @('success', 'error')
        $Response.Body.Results[1].resultText | Should -BeLike 'b.com*do not have access*'
        Should -Invoke Set-CIPPRemoteDomain -Times 1 -Exactly
        Should -Invoke Set-CIPPRemoteDomain -Times 0 -Exactly -ParameterFilter { $TenantFilter -eq 'b.com' }
    }

    It 'returns 403 when a restricted caller may manage none of the selected tenants' {
        Mock Test-CippAccess { @('id-a') }
        (Invoke-Endpoint @{ tenantFilter = 'b.com'; DomainName = 'contoso.com' }).StatusCode | Should -Be 403
        Should -Invoke Set-CIPPRemoteDomain -Times 0 -Exactly
    }
}
