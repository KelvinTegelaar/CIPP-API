function Test-CIPPAsyncDeploymentOwner {
    <#
    .SYNOPSIS
    Check that an async deployment job id is unused or holds one kind of job for one tenant

    .DESCRIPTION
    Answers whether a job may report progress under a job id it was handed. True when the id holds
    no CacheAsyncDeployments rows yet, or when every row it holds has this Source and this tenant.
    False otherwise, and when the rows or the tenant list cannot be read, so the caller runs without
    live progress. Never throws.

    .PARAMETER JobId
    The deployment job id

    .PARAMETER Source
    The Source the job writes on its own rows (e.g. Offboarding)

    .PARAMETER TenantFilter
    The tenant the job runs for, as a domain or a tenant id

    .PARAMETER TenantLookup
    The map from Get-CIPPTenantLookup, when the caller already holds one

    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$JobId,

        [Parameter(Mandatory = $true)]
        [string]$Source,

        [string]$TenantFilter,

        $TenantLookup
    )

    try {
        $TenantLookup ??= Get-CIPPTenantLookup -ErrorAction Stop
        $TenantKey = [string]($TenantLookup[$TenantFilter].customerId ?? $TenantFilter)
        $Table = Get-CIPPTable -TableName 'CacheAsyncDeployments'
        $SafeJobId = $JobId -replace "'", "''"
        foreach ($Row in @(Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$SafeJobId'" -Property PartitionKey, RowKey, Source, TenantFilter -ErrorAction Stop)) {
            if ($Row.Source -ne $Source -or [string]($TenantLookup[[string]$Row.TenantFilter].customerId ?? $Row.TenantFilter) -ne $TenantKey) { return $false }
        }
        return $true
    } catch {
        Write-Verbose "Failed to check async deployment job id: $($_.Exception.Message)"
        return $false
    }
}
