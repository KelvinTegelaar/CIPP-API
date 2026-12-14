BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')

    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function Set-CIPPStandardsCompareField { param($FieldName, $FieldValue, $Tenant, $LicenseAvailable) }
    function Get-CIPPTable { param($TableName) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function New-GraphGetRequest { param($uri, $tenantid) }
    function New-ExoRequest { param($tenantid, $cmdlet) }
    function Add-CIPPDbItem { param($TenantFilter, $Type, $Data, [switch]$AddCount, [switch]$ClearOnEmpty) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantCapabilities.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Functions/Test-CIPPStandardLicense.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPDB/Public/DBCache/Set-CIPPDBCacheExoPresetSecurityPolicy.ps1')
}

Describe 'Set-CIPPDBCacheExoPresetSecurityPolicy' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock Add-CIPPAzDataTableEntity {}
        Mock Add-CIPPDbItem {}
        Mock New-ExoRequest { [pscustomobject]@{ Identity = "$cmdlet rule" } }
    }

    It 'leaves the cache untouched when the licence lookup fails, also on a retry within the failure memo' {
        Mock New-GraphGetRequest { throw 'token expired' }

        Set-CIPPDBCacheExoPresetSecurityPolicy -TenantFilter 'failed.onmicrosoft.com'
        Set-CIPPDBCacheExoPresetSecurityPolicy -TenantFilter 'failed.onmicrosoft.com'

        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
        Should -Invoke Add-CIPPDbItem -Times 0
        Should -Invoke New-ExoRequest -Times 0
        Should -Invoke Write-LogMessage -Times 2 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }

    It 'writes the empty set when the tenant has no Defender for Office 365' {
        Mock New-GraphGetRequest { [pscustomobject]@{ servicePlans = @([pscustomobject]@{ servicePlanName = 'EXCHANGE_S_STANDARD'; provisioningStatus = 'Success' }) } }

        Set-CIPPDBCacheExoPresetSecurityPolicy -TenantFilter 'unlicensed.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoPresetSecurityPolicy' -and $ClearOnEmpty -and @($Data).Count -eq 0 }
        Should -Invoke New-ExoRequest -Times 0
    }

    It 'caches the preset rules on a licensed tenant with one licence lookup' {
        Mock New-GraphGetRequest { [pscustomobject]@{ servicePlans = @([pscustomobject]@{ servicePlanName = 'ATP_ENTERPRISE'; provisioningStatus = 'Success' }) } }

        Set-CIPPDBCacheExoPresetSecurityPolicy -TenantFilter 'licensed.onmicrosoft.com'

        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoPresetSecurityPolicy' -and -not $ClearOnEmpty -and @($Data).Count -eq 2 }
    }
}
