function Invoke-CIPPBaselineRemoteDomainTemplate {
    <#
    .SYNOPSIS
        RemoteDomainTemplate executor: creates the remote domain or updates the one covering the same domain name.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Remediate,
        $TenantFilter,
        $Current
    )

    if (-not $Current.templateBody) { return }
    $null = Set-CIPPRemoteDomain -TenantFilter $TenantFilter -Settings $Current.templateBody -APIName 'Baselines'
}
