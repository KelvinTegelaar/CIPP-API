function Invoke-CippTestCISAMSEXO111 {
    <#
    .SYNOPSIS
    Tests MS.EXO.11.1 - Impersonation protection checks SHOULD be used

    .DESCRIPTION
    Checks if both standard and strict EOP/ATP preset security policies are enabled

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
                Add-CippTestResult -Status 'Skipped' -ResultMarkdown $Result -Risk 'High' -Name 'Impersonation protection checks SHOULD be used' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection' -TestId 'CISAMSEXO111' -TenantFilter $Tenant
                return
            }

            $null = Get-CIPPTenantCapabilities -TenantFilter $Tenant -ErrorAction Stop
            if (-not (Test-CIPPStandardLicense -StandardName 'CISAMSEXO111' -TenantFilter $Tenant -Preset DefenderForOffice365 -SkipLog)) {
                Add-CippTestResult -Status 'Unlicensed' -ResultMarkdown 'This tenant is not licensed for Microsoft Defender for Office 365 (ATP). Required capabilities: ATP_ENTERPRISE, ATP_ENTERPRISE_GOV, THREAT_INTELLIGENCE, THREAT_INTELLIGENCE_GOV.' -Risk 'High' -Name 'Impersonation protection checks SHOULD be used' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection' -TestId 'CISAMSEXO111' -TenantFilter $Tenant
                return
            }
        }

        $StandardEOP = $PresetPolicies.Where({ $_.Identity -eq 'Standard Preset Security Policy' -and $_.State -eq 'Enabled' })
        $StrictEOP = $PresetPolicies.Where({ $_.Identity -eq 'Strict Preset Security Policy' -and $_.State -eq 'Enabled' })

        $StandardATP = $PresetPolicies.Where({ $_.Identity -like '*Preset Security Policy*' -and $_.ImpersonationProtectionState -eq 'Enabled' })

        $EnabledPolicies = [System.Collections.Generic.List[string]]::new()
        if ($StandardEOP) { $EnabledPolicies.Add('Standard EOP') }
        if ($StrictEOP) { $EnabledPolicies.Add('Strict EOP') }
        if ($StandardATP) { $EnabledPolicies.Add("$($StandardATP.Count) ATP policy/policies with impersonation protection") }

        if ($EnabledPolicies.Count -gt 0) {
            $Result = "✅ **Pass**: Preset security policies with impersonation protection are enabled:`n`n"
            $Result += ($EnabledPolicies | ForEach-Object { "- $_" }) -join "`n"
            $Status = 'Passed'
        } else {
            $Result = "❌ **Fail**: No preset security policies with impersonation protection enabled.`n`n"
            $Result += "Enable Standard or Strict preset security policies to provide impersonation protection."
            $Status = 'Failed'
        }

        Add-CippTestResult -TenantFilter $Tenant -TestId 'CISAMSEXO111' -Status $Status -ResultMarkdown $Result -Risk 'High' -Name 'Impersonation protection checks SHOULD be used' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection'

    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Add-CippTestResult -Status 'Failed' -ResultMarkdown "Test execution failed: $($ErrorMessage.NormalizedError)" -Risk 'High' -Name 'Impersonation protection checks SHOULD be used' -UserImpact 'Low' -ImplementationEffort 'Medium' -Category 'Email Protection' -TestId 'CISAMSEXO111' -TenantFilter $Tenant
    }
}
