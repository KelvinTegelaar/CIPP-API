function Get-CIPPTenantPartitionKey {
    <#
    .SYNOPSIS
        The partition keys a tenant's rows can be stored under.
    .DESCRIPTION
        New rows are written under the tenant's customerId (Primary). Rows saved before that are keyed by
        the domain that was the default at the time, so reads and deletes go through All: the customerId
        first, then the default domain, the initial domain and the value passed in, without duplicates.
        A tenant that cannot be resolved falls back to the value passed in. Keys are returned unescaped.
    .PARAMETER TenantFilter
        The tenant's customerId, default domain or initial domain.
    .PARAMETER Lookup
        A Get-CIPPTenantLookup result, so a caller that already built one does not read the tenants again.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$TenantFilter,
        $Lookup
    )

    $Tenant = ($Lookup ?? (Get-CIPPTenantLookup))[$TenantFilter]
    $Primary = if ($Tenant.customerId) { [string]$Tenant.customerId } else { $TenantFilter }
    $Seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $All = foreach ($Key in @($Primary, $Tenant.defaultDomainName, $Tenant.initialDomainName, $TenantFilter)) {
        if ($Key -and $Seen.Add([string]$Key)) { [string]$Key }
    }
    [PSCustomObject]@{
        Primary = $Primary
        All     = @($All)
        Tenant  = $Tenant
    }
}
