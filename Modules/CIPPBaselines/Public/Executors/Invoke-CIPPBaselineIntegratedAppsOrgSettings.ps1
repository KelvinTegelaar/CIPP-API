function Invoke-CIPPBaselineIntegratedAppsOrgSettings {
    <#
    .SYNOPSIS
        IntegratedAppsOrgSettings executor: PATCHes the org-wide Integrated apps settings that differ.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Remediate,
        $TenantFilter,
        $Current
    )

    $Changes = $Current.changes
    if (-not $Changes -or $Changes.Count -eq 0) { return }
    $Body = ConvertTo-Json -InputObject @{ workloadSettings = $Changes } -Depth 5 -Compress
    $Response = New-GraphPOSTRequest -type PATCH -uri 'https://admin.microsoft.com/fd/addins/api/v2/settings' -tenantid $TenantFilter -scope 'https://admin.microsoft.com/.default' -body $Body
    if ($Response.statusCode -and $Response.statusCode -ne 'Success') { throw "Microsoft did not accept the Integrated apps settings: $($Response.errorMessage ?? $Response.statusCode)" }
    Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Integrated Apps org settings: set $(@($Changes.Keys) -join ', ')" -Sev 'Info'
}
