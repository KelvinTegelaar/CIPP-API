# Pester tests for Invoke-ListAppInstallFailures
# Flattens the cached app install status rows into one row per failed app + device.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')

    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$ByTenant, [switch]$CountsOnly) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/Applications/Invoke-ListAppInstallFailures.ps1')

    function New-AppRow ($App) { [pscustomobject]@{ RowKey = "IntuneAppInstallStatusAggregate-$($App.id)"; Data = ($App | ConvertTo-Json -Compress -Depth 5) } }
    function Invoke-List ($Tenant) {
        Invoke-ListAppInstallFailures -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListAppInstallFailures' }; Headers = @{}; Query = [pscustomobject]@{ tenantFilter = $Tenant } })
    }
}

Describe 'Invoke-ListAppInstallFailures' {
    BeforeEach {
        $script:Cache = [ordered]@{
            'contoso.com'  = @(
                New-AppRow @{ id = 'app-1'; displayName = 'Reader'; appVersion = '1.0'; platform = 'Windows'; failedDeviceCount = 2; failedDevicePercentage = 20; failedDevices = @(
                        @{ deviceId = 'd1'; deviceName = 'PC-01'; userPrincipalName = 'user1@contoso.com'; errorCode = '0x80070643'; errorText = 'Fatal error during installation' }
                        @{ deviceId = 'd2'; deviceName = 'PC-02'; userPrincipalName = ''; errorCode = ''; errorText = '' }
                    )
                }
                New-AppRow @{ id = 'app-2'; displayName = 'Healthy'; failedDeviceCount = 0; failedDevices = $null }
                New-AppRow @{ id = 'app-3'; displayName = 'Not collected yet'; failedDeviceCount = 4; failedDevices = $null }
                [pscustomobject]@{ RowKey = 'broken'; Data = '{not json' }
            )
            'fabrikam.com' = @(
                New-AppRow @{ id = 'app-9'; displayName = 'Zip'; failedDeviceCount = 1; failedDevices = @(@{ deviceId = 'd9'; deviceName = 'PC-09'; errorCode = '0x87D1041C' }) }
            )
        }
        Mock Get-CIPPDbItem {
            if ($CountsOnly) { if ($TenantFilter -eq 'noapps.com') { [pscustomobject]@{ RowKey = 'IntuneAppInstallStatusAggregate-Count'; DataCount = 0 } }; return }
            if ($TenantFilter -eq 'AllTenants') { return $script:Cache }
            $One = [ordered]@{}
            if ($script:Cache.Contains($TenantFilter)) { $One[$TenantFilter] = $script:Cache[$TenantFilter] }
            $One
        }
    }

    It 'returns one row per failed app and device for a tenant' {
        $Response = Invoke-List 'contoso.com'

        $Response.StatusCode | Should -Be 200
        $Response.Body | Should -HaveCount 3
        $Response.Body[0..1].id | Should -Be @('d1', 'd2')
        $Response.Body[0].Tenant | Should -Be 'contoso.com'
        $Response.Body[0].deviceName | Should -Be 'PC-01'
        $Response.Body[0].appId | Should -Be 'app-1'
        $Response.Body[0].appName | Should -Be 'Reader'
        $Response.Body[0].appVersion | Should -Be '1.0'
        $Response.Body[0].errorCode | Should -Be '0x80070643'
        $Response.Body[0].errorText | Should -Be 'Fatal error during installation'
        $Response.Body[0].appFailedDevices | Should -Be 2
        $Response.Body.errorReported | Should -Be @($true, $false, $false)
    }

    It 'keeps a failing app whose devices were not collected as one row without a device' {
        $Row = (Invoke-List 'contoso.com').Body[2]

        $Row.appId | Should -Be 'app-3'
        $Row.appFailedDevices | Should -Be 4
        $Row.id | Should -BeNullOrEmpty
        $Row.errorText | Should -Match 'not collected'
    }

    It 'stamps each row with its tenant for AllTenants' {
        $Response = Invoke-List 'AllTenants'

        $Response.StatusCode | Should -Be 200
        $Response.Body.Tenant | Should -Be @('contoso.com', 'contoso.com', 'contoso.com', 'fabrikam.com')
    }

    It 'answers 404 when the tenant has nothing cached' {
        $Response = Invoke-List 'empty.com'

        $Response.StatusCode | Should -Be 404
        $Response.Body.Results | Should -Match 'Sync the report data first'
    }

    It 'answers an empty list, not 404, for a synced tenant without apps' {
        $Response = Invoke-List 'noapps.com'

        $Response.StatusCode | Should -Be 200
        $Response.Body | Should -HaveCount 0
    }

    It 'answers an empty list, not 404, when AllTenants has nothing cached' {
        $script:Cache = [ordered]@{}

        $Response = Invoke-List 'AllTenants'

        $Response.StatusCode | Should -Be 200
        $Response.Body | Should -HaveCount 0
    }

    It 'answers 500 when the cache read fails' {
        Mock Get-CIPPDbItem { throw 'table down' }

        (Invoke-List 'contoso.com').StatusCode | Should -Be 500
    }
}
