BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function New-ExoRequest { param($tenantid, $cmdlet) }
    function Add-CIPPDbItem { param($TenantFilter, $Type, $Data, [switch]$AddCount, [switch]$ClearOnEmpty) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPDBCacheSchedule.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPDB/Public/DBCache/Set-CIPPDBCacheExoOrganizationRelationship.ps1')
}

Describe 'Set-CIPPDBCacheExoOrganizationRelationship' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock Add-CIPPDbItem {}
    }

    It 'caches the relationships Exchange returns' {
        Mock New-ExoRequest { [pscustomobject]@{ Name = 'Partner'; Enabled = $true; FreeBusyAccessEnabled = $true } }

        Set-CIPPDBCacheExoOrganizationRelationship -TenantFilter 'contoso.com'

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $tenantid -eq 'contoso.com' -and $cmdlet -eq 'Get-OrganizationRelationship' }
        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoOrganizationRelationship' -and $Data.Name -eq 'Partner' -and -not $ClearOnEmpty }
    }

    It 'writes an empty set and clears old rows when the tenant has none' {
        Mock New-ExoRequest {}

        Set-CIPPDBCacheExoOrganizationRelationship -TenantFilter 'contoso.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoOrganizationRelationship' -and $ClearOnEmpty -and @($Data).Count -eq 0 }
    }

    It 'leaves the cache untouched when Exchange fails' {
        Mock New-ExoRequest { throw 'boom' }

        Set-CIPPDBCacheExoOrganizationRelationship -TenantFilter 'contoso.com'

        Should -Invoke Add-CIPPDbItem -Times 0
    }

    It 'is collected nightly with the Exchange configuration group' {
        (Get-CIPPDBCacheSchedule).ExchangeConfig.Types | Should -Contain 'ExoOrganizationRelationship'
    }
}
