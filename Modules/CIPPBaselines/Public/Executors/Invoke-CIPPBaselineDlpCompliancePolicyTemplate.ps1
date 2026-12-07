function Invoke-CIPPBaselineDlpCompliancePolicyTemplate {
    <#
    .SYNOPSIS
        DlpCompliancePolicyTemplate executor: deploys the instance's DLP policy template.
    .DESCRIPTION
        The classic's write: Set-CIPPDlpCompliancePolicy creates the policy and its rules,
        or updates them in place by name. Only remediable states reach here - the hook
        withholds the template when the deploy would change nothing (a PendingDeletion policy,
        or only settings the template does not state, which the deploy never clears).
        The helper reports failures as strings ('Could not deploy...'/'Failed...'), which
        become an honest thrown error.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Remediate,
        $TenantFilter,
        $Current
    )

    $Templates = @($Current.remediableTemplates)
    if ($Templates.Count -eq 0) {
        $Reasons = @(foreach ($Policy in @($Current.nonCompliantDlpPolicies)) { "$($Policy.Name): $($Policy.State) $(@($Policy.Fields) -join ', ')".Trim() }) -join '; '
        Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Deploying the DLP template would not change this policy, so nothing was written. $Reasons" -Sev 'Warning'
        return [pscustomobject]@{ Changed = $false }
    }
    foreach ($Template in $Templates) {
        $DeployResult = Set-CIPPDlpCompliancePolicy -TenantFilter $TenantFilter -Template $Template -APIName 'Baselines'
        if ("$DeployResult" -match '^(Could not deploy|Failed)') {
            throw "$DeployResult"
        }
        Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Deployed the DLP policy '$($Template.Name ?? $Template.name)': $DeployResult" -Sev 'Info'
    }
}
