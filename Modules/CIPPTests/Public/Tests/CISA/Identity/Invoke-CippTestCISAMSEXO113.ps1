function Invoke-CippTestCISAMSEXO113 {
    <#
    .SYNOPSIS
    Tests MS.EXO.11.3 - Mailbox intelligence SHALL be enabled

    .DESCRIPTION
    Checks if mailbox intelligence and impersonation protection are enabled in preset security policies

    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Tenant
    )

    try {
        $PresetPolicies = Get-CIPPTestData -TenantFilter $Tenant -Type 'ExoPresetSecurityPolicy' -ErrorAction Stop
        if (-not $PresetPolicies) {
            $PresetCount = Get-CIPPDbItem -TenantFilter $Tenant -Type 'ExoPresetSecurityPolicy' -CountsOnly -ErrorAction Stop
            if ($PresetCount.DataCount -ne 0) {
                $Result = if ($PresetCount) {
                    'ExoPresetSecurityPolicy cache is incomplete. Please refresh the cache for this tenant.'
                } else {
                    'ExoPresetSecurityPolicy cache not found. Please refresh the cache for this tenant.'
                }
                Add-CippTestResult -Status 'Skipped' -ResultMarkdown $Result -Risk 'High' -Name 'Mailbox intelligence SHALL be enabled' -UserImpact 'Low' -ImplementationEffort 'Low' -Category 'Email Protection' -TestId 'CISAMSEXO113' -TenantFilter $Tenant
                return
            }

            $null = Get-CIPPTenantCapabilities -TenantFilter $Tenant -ErrorAction Stop
            if (-not (Test-CIPPStandardLicense -StandardName 'CISAMSEXO113' -TenantFilter $Tenant -Preset DefenderForOffice365 -SkipLog)) {
                Add-CippTestResult -Status 'Unlicensed' -ResultMarkdown 'This tenant is not licensed for Microsoft Defender for Office 365 (ATP). Required capabilities: ATP_ENTERPRISE, ATP_ENTERPRISE_GOV, THREAT_INTELLIGENCE, THREAT_INTELLIGENCE_GOV.' -Risk 'High' -Name 'Mailbox intelligence SHALL be enabled' -UserImpact 'Low' -ImplementationEffort 'Low' -Category 'Email Protection' -TestId 'CISAMSEXO113' -TenantFilter $Tenant
                return
            }
        }

        $PoliciesWithIntelligence = $PresetPolicies.Where({
            ($_.EnableMailboxIntelligence -eq $true) -and
            ($_.EnableMailboxIntelligenceProtection -eq $true)
        })

        if ($PoliciesWithIntelligence.Count -gt 0) {
            $Result = [System.Text.StringBuilder]::new("✅ **Pass**: $($PoliciesWithIntelligence.Count) policy/policies have mailbox intelligence enabled:`n`n")
            $null = $Result.Append("| Policy | Mailbox Intelligence | Intelligence Protection | State |`n")
            $null = $Result.Append("| :----- | :------------------- | :---------------------- | :---- |`n")
            foreach ($Policy in $PoliciesWithIntelligence) {
                $null = $Result.Append("| $($Policy.Identity) | $($Policy.EnableMailboxIntelligence) | $($Policy.EnableMailboxIntelligenceProtection) | $($Policy.State) |`n")
            }
            $Status = 'Passed'
        } else {
            $Result = [System.Text.StringBuilder]::new("❌ **Fail**: No policies found with mailbox intelligence enabled.`n`n")
            $null = $Result.Append('Enable mailbox intelligence in preset security policies for AI-powered impersonation protection.')
            $Status = 'Failed'
        }

        Add-CippTestResult -TenantFilter $Tenant -TestId 'CISAMSEXO113' -Status $Status -ResultMarkdown $Result -Risk 'High' -Name 'Mailbox intelligence SHALL be enabled' -UserImpact 'Low' -ImplementationEffort 'Low' -Category 'Email Protection'

    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Add-CippTestResult -Status 'Failed' -ResultMarkdown "Test execution failed: $($ErrorMessage.NormalizedError)" -Risk 'High' -Name 'Mailbox intelligence SHALL be enabled' -UserImpact 'Low' -ImplementationEffort 'Low' -Category 'Email Protection' -TestId 'CISAMSEXO113' -TenantFilter $Tenant
    }
}
