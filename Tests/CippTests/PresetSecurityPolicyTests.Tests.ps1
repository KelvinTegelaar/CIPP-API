# The preset security policy tests read ExoPresetSecurityPolicy, which is collected empty when no preset is turned on.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CIPPTestData { [CmdletBinding()] param($TenantFilter, $Type) }
    function Get-CIPPDbItem { [CmdletBinding()] param($TenantFilter, $Type, [switch]$CountsOnly) }
    function Add-CippTestResult { [CmdletBinding()] param($TenantFilter, $TestId, $TestType, $Status, $ResultMarkdown, $Risk, $Name, $UserImpact, $ImplementationEffort, $Category) }
    function Get-CippException { [CmdletBinding()] param($Exception) @{ NormalizedError = $Exception.Exception.Message } }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantCapabilities.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Functions/Test-CIPPStandardLicense.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPTests/Public/Tests/CIS/Identity/Invoke-CippTestCIS_2_4_2.ps1')
    foreach ($Id in '111', '112', '113') {
        . (Join-Path $RepoRoot "Modules/CIPPTests/Public/Tests/CISA/Identity/Invoke-CippTestCISAMSEXO$Id.ps1")
    }
}

Describe '<_>' -ForEach @('CIS_2_4_2', 'CISAMSEXO111', 'CISAMSEXO112', 'CISAMSEXO113') {
    BeforeEach {
        Mock Add-CippTestResult { }
        Mock Get-CIPPTestData { }
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ ATP_ENTERPRISE = $true } }
        Mock Get-CIPPDbItem { [PSCustomObject]@{ RowKey = 'ExoPresetSecurityPolicy-Count'; DataCount = 0 } }
    }

    It 'fails when the cache was collected and no preset is turned on' {
        & "Invoke-CippTest$_" -Tenant 'contoso.onmicrosoft.com'
        Should -Invoke Add-CippTestResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Failed' -and $ResultMarkdown -notlike '*test*failed*' }
    }

    It 'is skipped when the cache was never collected' {
        Mock Get-CIPPDbItem { }
        & "Invoke-CippTest$_" -Tenant 'contoso.onmicrosoft.com'
        Should -Invoke Add-CippTestResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Skipped' -and $ResultMarkdown -like '*cache not found*' }
    }

    It 'is unlicensed without Defender for Office 365' {
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ EXCHANGE_S_STANDARD = $true } }
        & "Invoke-CippTest$_" -Tenant 'contoso.onmicrosoft.com'
        Should -Invoke Add-CippTestResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Unlicensed' }
    }

    It 'skips when a positive count has no readable rows' {
        Mock Get-CIPPDbItem { [PSCustomObject]@{ RowKey = 'ExoPresetSecurityPolicy-Count'; DataCount = 1 } }
        & "Invoke-CippTest$_" -Tenant 'contoso.onmicrosoft.com'
        Should -Invoke Add-CippTestResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Skipped' -and $ResultMarkdown -like '*cache is incomplete*' }
    }

    It 'reports a license lookup error on a collected empty cache' {
        Mock Get-CIPPTenantCapabilities { throw 'Capabilities unavailable' }
        & "Invoke-CippTest$_" -Tenant 'contoso.onmicrosoft.com'
        Should -Invoke Add-CippTestResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Failed' -and $ResultMarkdown -like '*Capabilities unavailable*' }
    }

    It 'grades a cached rule when capabilities are unavailable' {
        Mock Get-CIPPTenantCapabilities { throw 'Capabilities unavailable' }
        Mock Get-CIPPTestData {
            [PSCustomObject]@{
                Identity                            = 'Strict Preset Security Policy'
                State                               = 'Enabled'
                EnableSimilarUsersSafetyTips        = $true
                EnableMailboxIntelligence           = $true
                EnableMailboxIntelligenceProtection = $true
            }
        }
        & "Invoke-CippTest$_" -Tenant 'contoso.onmicrosoft.com'
        Should -Invoke Add-CippTestResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Passed' }
    }

    It 'reports a cache read error with a zero count' {
        $ErrorActionPreference = 'Continue'
        Mock Get-CIPPTestData { Write-Error 'Reporting cache unavailable' }
        & "Invoke-CippTest$_" -Tenant 'contoso.onmicrosoft.com'
        Should -Invoke Add-CippTestResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Failed' -and $ResultMarkdown -like '*Reporting cache unavailable*' }
    }
}
