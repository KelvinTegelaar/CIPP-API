function Invoke-CippTestCISAMSEXO112 {
    <#
    .SYNOPSIS
    Tests MS.EXO.11.2 - User warnings, comparable to the user safety tips included with EOP, SHOULD be displayed

    .DESCRIPTION
    Checks if impersonation safety tips are enabled in preset security policies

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
                Add-CippTestResult -Status 'Skipped' -ResultMarkdown $Result -Risk 'High' -Name 'User warnings comparable to EOP safety tips SHOULD be displayed' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection' -TestId 'CISAMSEXO112' -TenantFilter $Tenant
                return
            }

            $null = Get-CIPPTenantCapabilities -TenantFilter $Tenant -ErrorAction Stop
            if (-not (Test-CIPPStandardLicense -StandardName 'CISAMSEXO112' -TenantFilter $Tenant -Preset DefenderForOffice365 -SkipLog)) {
                Add-CippTestResult -Status 'Unlicensed' -ResultMarkdown 'This tenant is not licensed for Microsoft Defender for Office 365 (ATP). Required capabilities: ATP_ENTERPRISE, ATP_ENTERPRISE_GOV, THREAT_INTELLIGENCE, THREAT_INTELLIGENCE_GOV.' -Risk 'High' -Name 'User warnings comparable to EOP safety tips SHOULD be displayed' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection' -TestId 'CISAMSEXO112' -TenantFilter $Tenant
                return
            }
        }

        $PoliciesWithTips = $PresetPolicies.Where({
            ($_.EnableSimilarUsersSafetyTips -eq $true) -or
            ($_.EnableSimilarDomainsSafetyTips -eq $true) -or
            ($_.EnableUnusualCharactersSafetyTips -eq $true)
        })

        if ($PoliciesWithTips.Count -gt 0) {
            $Result = [System.Text.StringBuilder]::new("✅ **Pass**: $($PoliciesWithTips.Count) policy/policies have impersonation safety tips enabled:`n`n")
            $null = $Result.Append("| Policy | Similar Users Tips | Similar Domains Tips | Unusual Characters Tips |`n")
            $null = $Result.Append("| :----- | :----------------- | :------------------- | :---------------------- |`n")
            foreach ($Policy in $PoliciesWithTips) {
                $null = $Result.Append("| $($Policy.Identity) | $($Policy.EnableSimilarUsersSafetyTips) | $($Policy.EnableSimilarDomainsSafetyTips) | $($Policy.EnableUnusualCharactersSafetyTips) |`n")
            }
            $Status = 'Passed'
        } else {
            $Result = [System.Text.StringBuilder]::new("❌ **Fail**: No policies found with impersonation safety tips enabled.`n`n")
            $null = $Result.Append("Enable safety tips in preset security policies to warn users about potential impersonation.")
            $Status = 'Failed'
        }

        Add-CippTestResult -TenantFilter $Tenant -TestId 'CISAMSEXO112' -Status $Status -ResultMarkdown $Result -Risk 'High' -Name 'User warnings comparable to EOP safety tips SHOULD be displayed' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection'

    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Add-CippTestResult -Status 'Failed' -ResultMarkdown "Test execution failed: $($ErrorMessage.NormalizedError)" -Risk 'High' -Name 'User warnings comparable to EOP safety tips SHOULD be displayed' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection' -TestId 'CISAMSEXO112' -TenantFilter $Tenant
    }
}
