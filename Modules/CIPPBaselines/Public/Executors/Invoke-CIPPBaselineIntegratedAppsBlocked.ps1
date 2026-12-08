function Invoke-CIPPBaselineIntegratedAppsBlocked {
    <#
    .SYNOPSIS
        IntegratedAppsBlocked executor: blocks each selected app that is not blocked yet.
    .DESCRIPTION
        Reads each app's catalog entry for the ids a block needs, then blocks it. Continues past an app that fails and
        throws only when every app failed.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Remediate,
        $TenantFilter,
        $Current
    )

    $Apps = @($Current.missingApps)
    $Failed = 0
    foreach ($App in $Apps) {
        try {
            $Detail = (New-GraphGetRequest -uri "https://admin.microsoft.com/fd/addins/api/availableApps/$([uri]::EscapeDataString($App.titleId))?workload=MetaOS" -tenantid $TenantFilter -scope 'https://admin.microsoft.com/.default' -NoPagination $true).appDetail
            if (-not $Detail.titleId) { throw "$($App.title) is not in this tenant's app catalog" }
            $null = Set-CIPPIntegratedApp -TenantFilter $TenantFilter -Command BLOCK -App $Detail -APIName 'Baselines'
        } catch {
            $Failed++
            Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Block Integrated Apps: failed to block $($App.title): $($_.Exception.Message)" -Sev 'Error'
        }
    }
    if ($Apps.Count -gt 0 -and $Failed -eq $Apps.Count) { throw "Could not block any of the $($Apps.Count) selected app(s); see the log for each app." }
}
