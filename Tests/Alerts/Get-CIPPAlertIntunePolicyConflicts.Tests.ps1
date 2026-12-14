# Pester tests for Get-CIPPAlertIntunePolicyConflicts
# The alert reads pre-collected data from the CIPP reporting cache (Get-CIPPDbItem):
#   - Intune<PolicyType>_<policyId>  -> per-device compliance/config states (error/conflict)
#   - IntuneConfigurationPolicyDevices_<policyId> -> per-device report rows for settings catalog,
#     administrative template and endpoint security policies
#   - IntuneAppInstallStatusAggregate -> per-app install failure counts
# These tests mock the cache reads and verify aggregation, toggles, and error handling.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AlertPath = Join-Path $RepoRoot 'Modules/CIPPAlerts/Public/Alerts/Get-CIPPAlertIntunePolicyConflicts.ps1'

    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
    function Write-AlertTrace { param($cmdletName, $tenantFilter, $data) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function Test-CIPPStandardLicense { param($StandardName, $TenantFilter, $Preset, [switch]$SkipLog) }
    function Get-CIPPHostname { 'cipp.contoso.com' }

    # Build a cache row the way Add-CIPPDbItem stores it: RowKey "<Type>-<id>", Data = compressed JSON.
    function New-DbItem {
        param($Type, $Id, $Object)
        [pscustomobject]@{
            RowKey = "$Type-$Id"
            Data   = ($Object | ConvertTo-Json -Compress -Depth 10)
        }
    }

    . $AlertPath
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GraphHelper/Get-AlertContentHash.ps1')
}

Describe 'Get-CIPPAlertIntunePolicyConflicts' {
    BeforeEach {
        $script:CapturedData = $null
        $script:CapturedTenant = $null
        $script:CapturedErrorMessage = $null

        Mock -CommandName Test-CIPPStandardLicense -MockWith { $true }

        Mock -CommandName Write-AlertTrace -MockWith {
            param($cmdletName, $tenantFilter, $data)
            $script:CapturedData = $data
            $script:CapturedTenant = $tenantFilter
        }

        Mock -CommandName Write-LogMessage -MockWith {
            param($API, $tenant, $message, $sev, $LogData)
            $script:CapturedErrorMessage = $message
        }

        # Default cache: one compliance policy in conflict, one config profile in error, one failing app.
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            switch ($Type) {
                'IntuneDeviceCompliancePolicies' { New-DbItem $Type 'comp-1' @{ id = 'comp-1'; displayName = 'Compliance A' } }
                'IntuneDeviceCompliancePolicies_comp-1' { New-DbItem $Type 'd1' @{ id = 'd1'; status = 'conflict'; deviceDisplayName = 'PC-01'; userPrincipalName = 'user1@contoso.com' } }
                'IntuneDeviceConfigurations' { New-DbItem $Type 'cfg-1' @{ id = 'cfg-1'; displayName = 'Config A' } }
                'IntuneDeviceConfigurations_cfg-1' { New-DbItem $Type 'd2' @{ id = 'd2'; status = 'error'; deviceDisplayName = 'PC-02'; userPrincipalName = 'user2@contoso.com' } }
                'IntuneAppInstallStatusAggregate' { New-DbItem $Type 'app-1' @{ id = 'app-1'; displayName = 'App A'; appVersion = '1.2'; failedDeviceCount = 3; failedUserCount = 2; failedDevicePercentage = 12; platform = 'Windows' } }
                default { @() }
            }
        }
    }

    It 'defaults to aggregated alerting across compliance, config and app sources' {
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com'

        $CapturedTenant | Should -Be 'contoso.onmicrosoft.com'
        $CapturedData | Should -Not -BeNullOrEmpty
        $CapturedData.Count | Should -Be 1
        $CapturedData[0].PolicyIssues | Should -Be 2   # compliance conflict + config error
        $CapturedData[0].AppIssues | Should -Be 1
        $CapturedData[0].Issues.Count | Should -Be 3
    }

    It 'reports settings catalog, administrative template and endpoint security policies from the cached device report' {
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            switch ($Type) {
                'IntuneConfigurationPolicies' { New-DbItem $Type 'cat-1' @{ id = 'cat-1'; name = 'Catalog A' } }
                'IntuneConfigurationPolicyDevices_cat-1' {
                    New-DbItem $Type 'r1' @{ id = 'dev-1|PC-01|user-1'; IntuneDeviceId = 'dev-1'; DeviceName = 'PC-01'; UPN = 'user1@contoso.com'; ReportStatus = 'Conflict' }
                    New-DbItem $Type 'r2' @{ id = 'dev-2|PC-02|user-2'; IntuneDeviceId = 'dev-2'; DeviceName = 'PC-02'; UPN = 'user2@contoso.com'; ReportStatus = 'Succeeded' }
                    [pscustomobject]@{ RowKey = "$Type-Count"; Data = '{"Count":2}' }
                }
                'IntuneGroupPolicyConfigurations' { New-DbItem $Type 'admx-1' @{ id = 'admx-1'; displayName = 'ADMX A' } }
                'IntuneConfigurationPolicyDevices_admx-1' { New-DbItem $Type 'r3' @{ IntuneDeviceId = 'dev-3'; DeviceName = 'PC-03'; UPN = 'user3@contoso.com'; ReportStatus = 'error' } }
                'IntuneIntents' { New-DbItem $Type 'int-1' @{ id = 'int-1'; displayName = 'Intent A' } }
                'IntuneConfigurationPolicyDevices_int-1' { New-DbItem $Type 'r4' @{ IntuneDeviceId = 'dev-4'; DeviceName = 'PC-04'; UPN = 'user4@contoso.com'; ReportStatus = 'Error' } }
                default { @() }
            }
        }

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }

        $CapturedData.Count | Should -Be 3
        $CapturedData.PolicyType | Should -Be @('Settings catalog', 'Administrative template', 'Endpoint security')
        $Catalog = $CapturedData | Where-Object { $_.PolicyType -eq 'Settings catalog' }
        $Catalog.PolicyName | Should -Be 'Catalog A'
        $Catalog.IssueStatus | Should -Be 'Conflict'
        $Catalog.DeviceName | Should -Be 'PC-01'
        $Catalog.UPN | Should -Be 'user1@contoso.com'
        $Catalog.DeviceId | Should -Be 'dev-1'
        $Catalog.Message | Should -Be "Settings catalog policy 'Catalog A' is Conflict on device 'PC-01' for user1@contoso.com."
    }

    It 'labels a settings catalog policy built on an endpoint security template as endpoint security' {
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            switch ($Type) {
                'IntuneConfigurationPolicies' { New-DbItem $Type 'av-1' @{ id = 'av-1'; name = 'Defender AV'; templateReference = @{ templateFamily = 'endpointSecurityAntivirus' } } }
                'IntuneConfigurationPolicyDevices_av-1' { New-DbItem $Type 'r1' @{ id = 'dev-1|PC-01|user-1'; IntuneDeviceId = 'dev-1'; DeviceName = 'PC-01'; UPN = 'user1@contoso.com'; ReportStatus = 'Error' } }
                default { @() }
            }
        }

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }

        $CapturedData.PolicyType | Should -Be 'Endpoint security'
        $CapturedData.Message | Should -BeLike "Endpoint security policy 'Defender AV'*"
    }

    It 'leaves the user out of the message for a device-context row' {
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            switch ($Type) {
                'IntuneDeviceCompliancePolicies' { New-DbItem $Type 'comp-1' @{ id = 'comp-1'; displayName = 'Compliance A' } }
                'IntuneDeviceCompliancePolicies_comp-1' { New-DbItem $Type 'd1' @{ id = 'd1'; status = 'error'; deviceDisplayName = 'PC-01'; userPrincipalName = '' } }
                default { @() }
            }
        }

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }

        $CapturedData.Message | Should -Be "Compliance policy 'Compliance A' is error on device 'PC-01'."
    }

    It 'gives one user''s issues on different policies and devices separate lifecycle keys' {
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            switch ($Type) {
                'IntuneDeviceCompliancePolicies' { New-DbItem $Type 'comp-1' @{ id = 'comp-1'; displayName = 'Compliance A' } }
                'IntuneDeviceCompliancePolicies_comp-1' { New-DbItem $Type 'd1' @{ id = 'd1'; status = 'error'; deviceDisplayName = 'PC-01'; userPrincipalName = 'user1@contoso.com' } }
                'IntuneConfigurationPolicies' { New-DbItem $Type 'cat-1' @{ id = 'cat-1'; name = 'Catalog A' }; New-DbItem $Type 'cat-2' @{ id = 'cat-2'; name = 'Catalog B' } }
                'IntuneConfigurationPolicyDevices_cat-1' {
                    New-DbItem $Type 'r1' @{ id = 'dev-1|PC-01|user-1'; IntuneDeviceId = 'dev-1'; DeviceName = 'PC-01'; UPN = 'user1@contoso.com'; ReportStatus = 'Error' }
                    New-DbItem $Type 'r2' @{ id = 'dev-2|PC-02|user-1'; IntuneDeviceId = 'dev-2'; DeviceName = 'PC-02'; UPN = 'user1@contoso.com'; ReportStatus = 'Error' }
                }
                'IntuneConfigurationPolicyDevices_cat-2' { New-DbItem $Type 'r1' @{ id = 'dev-1|PC-01|user-1'; IntuneDeviceId = 'dev-1'; DeviceName = 'PC-01'; UPN = 'user1@contoso.com'; ReportStatus = 'Error' } }
                default { @() }
            }
        }

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }

        $CapturedData.Count | Should -Be 4
        $Hashes = @($CapturedData | ForEach-Object { Get-AlertContentHash -AlertItem $_ })
        $Hashes.KeyField | Select-Object -Unique | Should -Be 'Id'
        @($Hashes.ContentHash | Select-Object -Unique) | Should -HaveCount 4
    }

    It 'emits per-issue alerts when AlertEachIssue is true' {
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }

        $CapturedData | Should -Not -BeNullOrEmpty
        $CapturedData.Count | Should -Be 3
        ($CapturedData | Where-Object { $_.Type -eq 'Policy' }).Count | Should -Be 2
        ($CapturedData | Where-Object { $_.Type -eq 'Application' }).Count | Should -Be 1
    }

    It 'supports legacy Aggregate=false for per-issue alerts' {
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ Aggregate = $false }

        $CapturedData | Should -Not -BeNullOrEmpty
        $CapturedData.Count | Should -Be 3
    }

    It 'honors IncludePolicies toggle' {
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ IncludePolicies = $false }

        $CapturedData | Should -Not -BeNullOrEmpty
        $CapturedData.Count | Should -Be 1
        $CapturedData[0].PolicyIssues | Should -Be 0
        $CapturedData[0].AppIssues | Should -Be 1
        $CapturedData[0].Issues.Count | Should -Be 1
    }

    It 'honors IncludeApplications toggle' {
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ IncludeApplications = $false }

        $CapturedData | Should -Not -BeNullOrEmpty
        $CapturedData[0].PolicyIssues | Should -Be 2
        $CapturedData[0].AppIssues | Should -Be 0
        ($CapturedData[0].Issues | Where-Object { $_.Type -eq 'Application' }).Count | Should -Be 0
    }

    It 'suppresses conflict states (and apps) when only AlertConflicts is requested' {
        # Only conflicts requested: config 'error' state and app failures are both suppressed,
        # leaving just the compliance conflict.
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertErrors = $false; Aggregate = $false }

        $CapturedData | Should -Not -BeNullOrEmpty
        $CapturedData.Count | Should -Be 1
        $CapturedData[0].Type | Should -Be 'Policy'
        $CapturedData[0].IssueStatus | Should -Be 'conflict'
        $CapturedData[0].PolicyType | Should -Be 'Compliance'
    }

    It 'reports aggregate app failure detail' {
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true; IncludePolicies = $false }

        $AppIssue = $CapturedData | Where-Object { $_.Type -eq 'Application' }
        $AppIssue.FailedDeviceCount | Should -Be 3
        $AppIssue.Message | Should -Be "App 'App A' version 1.2 failed to install on 3 device(s) (12%)."
        $AppIssue.AppId | Should -Be 'app-1'
        $AppIssue.AppDetailUrl | Should -Be 'https://cipp.contoso.com/endpoint/applications/list/app/install-failures?appId=app-1&tenantFilter=contoso.onmicrosoft.com'
    }

    It 'keeps an app issue the same alert when its failure count changes, and same-named apps apart' {
        $script:Failed = 3
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            if ($Type -eq 'IntuneAppInstallStatusAggregate') {
                New-DbItem $Type 'app-1' @{ id = 'app-1'; displayName = 'Reader'; appVersion = '1.0'; failedDeviceCount = $script:Failed; failedDevicePercentage = 10 }
                New-DbItem $Type 'app-2' @{ id = 'app-2'; displayName = 'Reader'; failedDeviceCount = 1; failedDevicePercentage = 5 }
            }
        }

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }
        $Before = @($CapturedData | ForEach-Object { Get-AlertContentHash -AlertItem $_ })
        $CapturedData[1].Message | Should -Be "App 'Reader' failed to install on 1 device(s) (5%)."
        $CapturedData[0].PSObject.Properties.Name | Should -Not -Contain 'UserPrincipalName'

        $script:Failed = 7
        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }
        $After = @($CapturedData | ForEach-Object { Get-AlertContentHash -AlertItem $_ })

        $Before.KeyField | Select-Object -Unique | Should -Be 'Id'
        $After.ContentHash | Should -Be $Before.ContentHash
        @($Before.ContentHash | Select-Object -Unique) | Should -HaveCount 2
    }

    It 'names the cached failed devices and their error, up to five' {
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            if ($Type -eq 'IntuneAppInstallStatusAggregate') {
                New-DbItem $Type 'app-1' @{ id = 'app-1'; displayName = 'Two'; failedDeviceCount = 2; failedDevicePercentage = 10; failedDevices = @(
                        @{ deviceName = 'PC-01'; errorText = 'Fatal error during installation'; errorCode = '0x80070643' }
                        @{ deviceName = 'PC-02'; errorText = ''; errorCode = '' }
                    )
                }
                New-DbItem $Type 'app-2' @{ id = 'app-2'; displayName = 'Many'; failedDeviceCount = 8; failedDevicePercentage = 40; failedDevices = @(1..6 | ForEach-Object { @{ deviceName = "PC-$_"; errorCode = '0x1' } }) }
            }
        }

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue @{ AlertEachIssue = $true }

        $CapturedData[0].Message | Should -Be "App 'Two' failed to install on 2 device(s) (10%): PC-01 (Fatal error during installation 0x80070643), PC-02."
        $CapturedData[1].Message | Should -Be "App 'Many' failed to install on 8 device(s) (40%): PC-1 (0x1), PC-2 (0x1), PC-3 (0x1), PC-4 (0x1), PC-5 (0x1) and 3 more."
    }

    It 'reports only apps that reach both failure minimums' -ForEach @(
        @{ InputValue = @{}; Expected = @('one', 'few', 'many') }
        @{ InputValue = @{ MinFailedDevices = ''; MinFailedPercentage = '' }; Expected = @('one', 'few', 'many') }
        @{ InputValue = @{ MinFailedDevices = 2 }; Expected = @('few', 'many') }
        @{ InputValue = @{ MinFailedPercentage = '5' }; Expected = @('one', 'many') }
        @{ InputValue = @{ MinFailedDevices = 2; MinFailedPercentage = 5 }; Expected = @('many') }
    ) {
        Mock -CommandName Get-CIPPDbItem -MockWith {
            param($TenantFilter, $Type, [switch]$CountsOnly)
            if ($Type -eq 'IntuneAppInstallStatusAggregate') {
                New-DbItem $Type 'one' @{ id = 'one'; displayName = 'One'; failedDeviceCount = 1; failedDevicePercentage = 50 }
                New-DbItem $Type 'few' @{ id = 'few'; displayName = 'Few'; failedDeviceCount = 2; failedDevicePercentage = 1.5 }
                New-DbItem $Type 'many' @{ id = 'many'; displayName = 'Many'; failedDeviceCount = 9; failedDevicePercentage = 5 }
                New-DbItem $Type 'ok' @{ id = 'ok'; displayName = 'Ok'; failedDeviceCount = 0; failedDevicePercentage = 0 }
            }
        }

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com' -InputValue ($InputValue + @{ AlertEachIssue = $true })

        @($CapturedData.AppId) | Should -Be $Expected
    }

    It 'skips processing when license check fails' {
        Mock -CommandName Test-CIPPStandardLicense -MockWith { $false } -Verifiable

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com'

        $CapturedData | Should -BeNullOrEmpty
        $CapturedTenant | Should -BeNullOrEmpty
    }

    It 'writes alert message when a cache read fails' {
        Mock -CommandName Get-CIPPDbItem -MockWith { throw 'DB failure' } -Verifiable

        Get-CIPPAlertIntunePolicyConflicts -TenantFilter 'contoso.onmicrosoft.com'

        $CapturedData | Should -BeNullOrEmpty
        $CapturedErrorMessage | Should -Match 'Failed to read cached'
        $CapturedErrorMessage | Should -Match 'DB failure'
    }
}
