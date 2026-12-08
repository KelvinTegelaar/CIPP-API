function Invoke-CIPPBaselineIntegratedAppDeploy {
    <#
    .SYNOPSIS
        IntegratedAppDeploy executor: deploys, updates or reassigns the instance's app.
    .DESCRIPTION
        Reads the tenant's deployed apps live (not the pre-run cache) so a custom app is never uploaded twice, then
        hands the app and assignment the prepare hook carried to Invoke-CIPPIntegratedAppTemplate.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Remediate,
        $TenantFilter,
        $Current
    )

    $Template = $Current.templateBody
    if (-not $Template) { throw 'The app to deploy could not be read.' }
    $Result = Invoke-CIPPIntegratedAppTemplate -TenantFilter $TenantFilter -Template $Template -APIName 'Baselines'
    Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Deploy Integrated App '$($Template.displayName)': $Result" -Sev 'Info'
}
