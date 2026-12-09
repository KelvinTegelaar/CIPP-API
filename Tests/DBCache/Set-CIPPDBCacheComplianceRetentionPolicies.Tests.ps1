BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Test-CIPPStandardLicense { param($StandardName, $TenantFilter, $Preset, [switch]$SkipLog) }
    function Get-Tenants { param($TenantFilter) }
    function New-ExoRequest { param($TenantId, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp) }
    function Add-CIPPDbItem { param($TenantFilter, $Type, $Data, [switch]$AddCount, [switch]$ClearOnEmpty) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }

    . (Join-Path $RepoRoot 'Modules/CIPPDB/Public/DBCache/Set-CIPPDBCacheComplianceRetentionPolicies.ps1')
}

Describe 'Set-CIPPDBCacheComplianceRetentionPolicies' {
    BeforeEach {
        $script:Reads = @{
            Classic = @([pscustomobject]@{ Name = 'Mail 7 years'; Guid = '11111111-1111-1111-1111-111111111111'; Type = 'Hold' })
            Teams   = @([pscustomobject]@{ Name = 'Legacy Teams'; Guid = '33333333-3333-3333-3333-333333333333'; Type = 'Hold' })
            App     = @([pscustomobject]@{ Name = 'Teams chats 7 years'; Guid = '22222222-2222-2222-2222-222222222222'; Type = 'AppRetention' })
        }
        Mock Test-CIPPStandardLicense { $true }
        Mock Get-Tenants { [pscustomobject]@{ customerId = 'cid-1'; defaultDomainName = 'contoso.onmicrosoft.com' } }
        Mock Write-LogMessage {}
        Mock Add-CIPPDbItem {}
        Mock New-ExoRequest {
            switch ($cmdlet) {
                'Get-RetentionCompliancePolicy' { if ($cmdParams.TeamsPolicyOnly) { $script:Reads.Teams } else { $script:Reads.Classic } }
                'Get-AppRetentionCompliancePolicy' { $script:Reads.App }
            }
        }
    }

    It 'caches classic, Teams-only and app retention policies under one type' {
        Set-CIPPDBCacheComplianceRetentionPolicies -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter {
            $Type -eq 'ComplianceRetentionPolicies' -and $AddCount -and -not $ClearOnEmpty -and
            (@($Data).Name -join '|') -eq 'Mail 7 years|Legacy Teams|Teams chats 7 years'
        }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-AppRetentionCompliancePolicy' -and $TenantId -eq 'cid-1' -and $AsApp }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly -and $AsApp }
    }

    It 'caches a policy once when more than one read returns it' {
        $script:Reads.Teams = @($script:Reads.Classic[0], $script:Reads.Teams[0])
        $script:Reads.App = @($script:Reads.App[0], $script:Reads.Classic[0])

        Set-CIPPDBCacheComplianceRetentionPolicies -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { (@($Data).Name -join '|') -eq 'Mail 7 years|Legacy Teams|Teams chats 7 years' }
    }

    It 'caches a tenant whose only retention policy is an app policy' {
        $script:Reads.Classic = @()
        $script:Reads.Teams = @()

        Set-CIPPDBCacheComplianceRetentionPolicies -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { -not $ClearOnEmpty -and (@($Data).Name -join '|') -eq 'Teams chats 7 years' }
    }

    It 'records an empty set when no read returns a policy' {
        $script:Reads = @{ Classic = @(); Teams = @(); App = @() }

        Set-CIPPDBCacheComplianceRetentionPolicies -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $ClearOnEmpty -and @($Data).Count -eq 0 }
    }

    It 'keeps the stored rows and logs a warning when the <Read> read fails' -ForEach @(
        @{ Read = 'classic'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and -not $cmdParams.TeamsPolicyOnly } }
        @{ Read = 'Teams-only'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly } }
        @{ Read = 'app'; Filter = { $cmdlet -eq 'Get-AppRetentionCompliancePolicy' } }
    ) {
        Mock New-ExoRequest { throw 'Forbidden' } -ParameterFilter $Filter

        Set-CIPPDBCacheComplianceRetentionPolicies -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' -and $message -like '*Forbidden*' }
    }

    It 'records an empty set without reading Exchange when the tenant has no Compliance licence' {
        Mock Test-CIPPStandardLicense { $false }

        Set-CIPPDBCacheComplianceRetentionPolicies -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $ClearOnEmpty -and @($Data).Count -eq 0 }
        Should -Invoke Test-CIPPStandardLicense -Times 1 -Exactly -ParameterFilter { $Preset -eq 'Compliance' }
        Should -Invoke New-ExoRequest -Times 0
    }
}

Describe 'Set-CIPPDBCacheComplianceRetentionPolicies when a read writes a non-terminating error' {
    BeforeAll {
        function New-ExoRequest {
            [CmdletBinding()]
            param($TenantId, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp)
            if (& $script:FailWhen) { Write-Error 'Forbidden'; return }
            [pscustomobject]@{ Name = "$cmdlet $($cmdParams.TeamsPolicyOnly)"; Guid = [guid]::NewGuid().ToString(); Type = 'Hold' }
        }
    }
    BeforeEach {
        Mock Test-CIPPStandardLicense { $true }
        Mock Get-Tenants { [pscustomobject]@{ customerId = 'cid-1'; defaultDomainName = 'contoso.onmicrosoft.com' } }
        Mock Write-LogMessage {}
        Mock Add-CIPPDbItem {}
    }

    It 'keeps the stored rows and logs a warning when the <Read> read fails' -ForEach @(
        @{ Read = 'classic'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and -not $cmdParams.TeamsPolicyOnly } }
        @{ Read = 'Teams-only'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly } }
        @{ Read = 'app'; Filter = { $cmdlet -eq 'Get-AppRetentionCompliancePolicy' } }
    ) {
        $ErrorActionPreference = 'Continue'
        $script:FailWhen = $Filter

        Set-CIPPDBCacheComplianceRetentionPolicies -TenantFilter 'contoso.onmicrosoft.com' 2>$null

        Should -Invoke Add-CIPPDbItem -Times 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' -and $message -like '*Forbidden*' }
    }
}
