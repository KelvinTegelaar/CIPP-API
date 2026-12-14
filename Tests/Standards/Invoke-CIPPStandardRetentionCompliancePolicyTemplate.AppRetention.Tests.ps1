BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Set-CIPPStandardsCompareField { param($FieldName, $CurrentValue, $ExpectedValue, $TenantFilter) }
    function Write-StandardsAlert { param($message, $object, $tenant, $standardName, $standardId) }
    function Set-CIPPRetentionCompliancePolicy { param($TenantFilter, $Template, $APIName) }

    . (Join-Path $RepoRoot 'Modules/CIPPStandards/Public/Standards/Invoke-CIPPStandardRetentionCompliancePolicyTemplate.ps1')
}

Describe 'Invoke-CIPPStandardRetentionCompliancePolicyTemplate report' {
    BeforeEach {
        Mock New-ExoRequest {
            switch ($cmdlet) {
                'Get-RetentionCompliancePolicy' {
                    if ($cmdParams.TeamsPolicyOnly) { [pscustomobject]@{ Name = 'Legacy Teams' } } else { [pscustomobject]@{ Name = 'Mail 7 years' } }
                }
                'Get-AppRetentionCompliancePolicy' { [pscustomobject]@{ Name = 'Teams chats 7 years' } }
            }
        }
        Mock Get-CIPPAzDataTableEntity {
            [pscustomobject]@{ JSON = '{"name":"Mail 7 years"}' }
            [pscustomobject]@{ JSON = '{"name":"Legacy Teams"}' }
            [pscustomobject]@{ JSON = '{"name":"Teams chats 7 years"}' }
            [pscustomobject]@{ JSON = '{"name":"Not deployed"}' }
        }
        Mock Set-CIPPStandardsCompareField {}
        Mock Write-StandardsAlert {}
    }

    It 'counts classic and Teams-only policies, not an app retention policy of the same name' {
        Invoke-CIPPStandardRetentionCompliancePolicyTemplate -Tenant 'contoso.onmicrosoft.com' -Settings ([pscustomobject]@{ report = $true; retentionCompliancePolicyTemplate = @('t1', 't2', 't3', 't4') })

        Should -Invoke Set-CIPPStandardsCompareField -Times 1 -Exactly -ParameterFilter {
            (@($CurrentValue.MissingPolicies) -join '|') -eq 'Teams chats 7 years|Not deployed'
        }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly -and $tenantid -eq 'contoso.onmicrosoft.com' -and $AsApp }
        Should -Invoke New-ExoRequest -Times 0 -ParameterFilter { $cmdlet -eq 'Get-AppRetentionCompliancePolicy' }
    }

    It 'reports nothing missing and deploys each template when every template has a classic policy' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ JSON = '{"name":"Mail 7 years"}' } }
        Mock Set-CIPPRetentionCompliancePolicy { 'ok' }

        Invoke-CIPPStandardRetentionCompliancePolicyTemplate -Tenant 'contoso.onmicrosoft.com' -Settings ([pscustomobject]@{ remediate = $true; report = $true; alert = $true; retentionCompliancePolicyTemplate = @('t1') })

        Should -Invoke Set-CIPPRetentionCompliancePolicy -Times 1 -Exactly -ParameterFilter { $Template.name -eq 'Mail 7 years' -and $TenantFilter -eq 'contoso.onmicrosoft.com' }
        Should -Invoke Set-CIPPStandardsCompareField -Times 1 -Exactly -ParameterFilter { @($CurrentValue.MissingPolicies).Count -eq 0 }
        Should -Invoke Write-StandardsAlert -Times 0
    }

    It 'does not publish a partial comparison when the <Read> read fails' -ForEach @(
        @{ Read = 'retention policy'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and -not $cmdParams.TeamsPolicyOnly } }
        @{ Read = 'Teams-only'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly } }
    ) {
        Mock New-ExoRequest { throw 'Retention policy read failed' } -ParameterFilter $Filter

        {
            Invoke-CIPPStandardRetentionCompliancePolicyTemplate -Tenant 'contoso.onmicrosoft.com' -Settings ([pscustomobject]@{
                    report = $true
                    alert = $true
                    retentionCompliancePolicyTemplate = @('t1', 't2', 't3', 't4')
                })
        } | Should -Throw '*Retention policy read failed*'

        Should -Invoke Set-CIPPStandardsCompareField -Times 0
        Should -Invoke Write-StandardsAlert -Times 0
    }
}

Describe 'Invoke-CIPPStandardRetentionCompliancePolicyTemplate when a read writes a non-terminating error' {
    BeforeAll {
        function New-ExoRequest {
            [CmdletBinding()]
            param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp)
            if (& $script:FailWhen) { Write-Error 'Retention policy read failed'; return }
            [pscustomobject]@{ Name = 'Mail 7 years' }
        }
    }
    BeforeEach {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ JSON = '{"name":"Mail 7 years"}' } }
        Mock Set-CIPPStandardsCompareField {}
        Mock Write-StandardsAlert {}
    }

    It 'does not publish a partial comparison when the <Read> read fails' -ForEach @(
        @{ Read = 'retention policy'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and -not $cmdParams.TeamsPolicyOnly } }
        @{ Read = 'Teams-only'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly } }
    ) {
        $ErrorActionPreference = 'Continue'
        $script:FailWhen = $Filter

        {
            Invoke-CIPPStandardRetentionCompliancePolicyTemplate -Tenant 'contoso.onmicrosoft.com' -Settings ([pscustomobject]@{ report = $true; alert = $true; retentionCompliancePolicyTemplate = @('t1') }) 2>$null
        } | Should -Throw '*Retention policy read failed*'

        Should -Invoke Set-CIPPStandardsCompareField -Times 0
        Should -Invoke Write-StandardsAlert -Times 0
    }
}
