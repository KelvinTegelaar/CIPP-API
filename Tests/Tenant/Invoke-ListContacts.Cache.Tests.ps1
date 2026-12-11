# Pester tests for the cached paths of Invoke-ListContacts (AllTenants and UseReportDB).

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')

    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$ByTenant) }
    function Get-CIPPReportPage { param($TenantFilter, $Type, $PageSize, $ContinuationToken, $Report) }
    function New-EXORequest { param($tenantid, $cmdlet, $cmdParams) }
    function New-GraphGetRequest { param($uri, $tenantid) }
    function Get-NormalizedError { param($Message) $Message }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Email-Exchange/Administration/Contacts/Invoke-ListContacts.ps1')

    function New-ContactRow ($Name) {
        [pscustomobject]@{ RowKey = "ExoMailContacts-$Name"; Data = (@{ DisplayName = $Name; WindowsEmailAddress = "$Name@example.com"; IsDirSynced = $false } | ConvertTo-Json -Compress) }
    }
    function Invoke-List ($Query) {
        Invoke-ListContacts -Request ([pscustomobject]@{ Query = [pscustomobject]$Query })
    }
}

Describe 'Invoke-ListContacts cached paths' {
    BeforeEach {
        $script:Cache = [ordered]@{
            'contoso.com'  = @((New-ContactRow 'jo'), (New-ContactRow 'sam'))
            'fabrikam.com' = @((New-ContactRow 'kim'), [pscustomobject]@{ RowKey = 'broken'; Data = '{not json' })
        }
        Mock Get-CIPPDbItem {
            if ($ByTenant) { return $script:Cache }
            if (-not $script:Cache.Contains($TenantFilter)) { return }
            $script:Cache[$TenantFilter]
            [pscustomobject]@{ RowKey = 'ExoMailContacts-Count'; DataCount = 2 }
        }
        Mock New-EXORequest { throw 'live Exchange must not be called' }
        Mock New-GraphGetRequest { throw 'live Graph must not be called' }
    }

    It 'lists every tenant from the cache as a bare array stamped with Tenant' {
        $Response = Invoke-List @{ tenantFilter = 'AllTenants' }

        $Response.StatusCode | Should -Be 200
        $Response.Body | Should -HaveCount 3
        $Response.Body.DisplayName | Should -Be @('jo', 'sam', 'kim')
        $Response.Body.Tenant | Should -Be @('contoso.com', 'contoso.com', 'fabrikam.com')
    }

    It 'reads one tenant from the cache with UseReportDB and skips the count row' {
        $Response = Invoke-List @{ tenantFilter = 'contoso.com'; UseReportDB = 'true' }

        $Response.StatusCode | Should -Be 200
        $Response.Body | Should -HaveCount 2
        $Response.Body[0].WindowsEmailAddress | Should -Be 'jo@example.com'
    }

    It 'skips a malformed cached row instead of failing the tenant' {
        $Response = Invoke-List @{ tenantFilter = 'fabrikam.com'; UseReportDB = 'true' }

        $Response.StatusCode | Should -Be 200
        $Response.Body.DisplayName | Should -Be 'kim'
    }

    It 'answers 404 when the tenant has nothing cached' {
        $Response = Invoke-List @{ tenantFilter = 'empty.com'; UseReportDB = 'true' }

        $Response.StatusCode | Should -Be 404
        $Response.Body | Should -Match 'Sync the report data first'
    }

    It 'hands a paged read to Get-CIPPReportPage' {
        Mock Get-CIPPReportPage { @{ Results = @(); Metadata = @{} } }

        $Response = Invoke-List @{ tenantFilter = 'AllTenants'; manualPagination = 'true' }

        $Response.StatusCode | Should -Be 200
        Should -Invoke Get-CIPPReportPage -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoMailContacts' -and $TenantFilter -eq 'AllTenants' }
    }

    It 'stays live for a single tenant without UseReportDB' {
        Mock New-EXORequest { [pscustomobject]@{ DisplayName = 'live'; WindowsEmailAddress = 'live@example.com' } }
        Mock New-GraphGetRequest { }

        $Response = Invoke-List @{ tenantFilter = 'contoso.com' }

        $Response.StatusCode | Should -Be 200
        $Response.Body.DisplayName | Should -Be 'live'
        Should -Invoke Get-CIPPDbItem -Times 0 -Exactly
    }
}
