# Pester tests for Set-CIPPDBCacheSharePointUsageReport
# The tenant quota is one row per tenant. It needs a fixed id: without one Add-CIPPDbItem keys the row
# on a new GUID each run, and two runs inside its cleanup margin leave two rows for readers to trip on.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Test-CIPPStandardLicense { param($StandardName, $TenantFilter, $Preset, [switch]$SkipLog) }
    function Get-SharePointAdminLink { param($Public, $tenantFilter) }
    function New-GraphGetRequest { param($extraHeaders, $scope, $tenantid, $uri, $asapp, [switch]$UseCertificate) }
    function Add-CIPPDbItem { param($TenantFilter, $Type, $Data, [switch]$AddCount, [switch]$ClearOnEmpty) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) }

    . (Join-Path $RepoRoot 'Modules/CIPPDB/Public/DBCache/Set-CIPPDBCacheSharePointUsageReport.ps1')
}

Describe 'Set-CIPPDBCacheSharePointUsageReport' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock Test-CIPPStandardLicense { $true }
        Mock Get-SharePointAdminLink { @{ AdminUrl = 'https://contoso-admin.sharepoint.com' } }
        Mock Add-CIPPDbItem { }
        Mock New-GraphGetRequest {
            [pscustomobject]@{ GeoLocation = 'EUR'; GeoUsedStorageMB = 250; TenantStorageMB = 1000 }
            [pscustomobject]@{ GeoLocation = 'NAM'; GeoUsedStorageMB = 150; TenantStorageMB = 1000 }
        }
    }

    It 'writes the quota as one row with the same id on every run' {
        Set-CIPPDBCacheSharePointUsageReport -TenantFilter 'contoso.com'
        Set-CIPPDBCacheSharePointUsageReport -TenantFilter 'contoso.com'

        Should -Invoke Add-CIPPDbItem -Times 2 -Exactly -ParameterFilter {
            $Type -eq 'SharePointUsageReport' -and @($Data).Count -eq 1 -and $Data.id -eq 'TenantQuota'
        }
    }

    It 'sums used storage across geo locations against the shared tenant pool' {
        Set-CIPPDBCacheSharePointUsageReport -TenantFilter 'contoso.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter {
            $Data.GeoUsedStorageMB -eq 400 -and $Data.TenantStorageMB -eq 1000 -and $Data.Percentage -eq 40 -and @($Data.GeoLocations).Count -eq 2
        }
    }
}
