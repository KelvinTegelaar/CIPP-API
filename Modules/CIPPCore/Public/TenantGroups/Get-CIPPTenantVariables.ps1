function Get-CIPPTenantVariables {
    <#
    .SYNOPSIS
        Retrieves custom variables for a specific tenant
    .DESCRIPTION
        This function retrieves custom variables from the CippReplacemap table for a specific tenant,
        including both tenant-specific and global (AllTenants) variables. Tenant-specific variables
        take precedence over global variables.
    .PARAMETER TenantFilter
        The tenant filter (customerId or defaultDomainName)
    .PARAMETER IncludeGlobal
        Include global variables (AllTenants) in the results
    .FUNCTIONALITY
        Internal
    .EXAMPLE
        Get-CIPPTenantVariables -TenantFilter 'contoso.com'
    .EXAMPLE
        Get-CIPPTenantVariables -TenantFilter 'eda053f2-4add-41dc-9feb-78a5fc0934c9' -IncludeGlobal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [switch]$IncludeGlobal
    )

    # A failed read throws instead of returning an empty map: no variables is an answer that dynamic
    # group rules act on, and the caller keeps a tenant's membership when its variables cannot be read.
    $ReplaceTable = Get-CIPPTable -tablename 'CippReplacemap'
    $Variables = @{}

    $Tenant = Get-Tenants -TenantFilter $TenantFilter -ErrorAction Stop
    if (!$Tenant) {
        throw "Tenant not found: $TenantFilter"
    }

    # Load global variables first if requested (lower priority)
    if ($IncludeGlobal) {
        foreach ($Var in (Get-CIPPAzDataTableEntity @ReplaceTable -Filter "PartitionKey eq 'AllTenants'" -ErrorAction Stop)) {
            $Variables[$Var.RowKey] = @{
                Value       = $Var.Value
                Description = $Var.Description
                Scope       = 'Global'
            }
        }
    }

    # Tenant-specific variables overwrite global ones. Rows are keyed by customerId, older ones by default domain.
    $TenantMap = Get-CIPPAzDataTableEntity @ReplaceTable -Filter "PartitionKey eq '$($Tenant.customerId)'" -ErrorAction Stop
    if (!$TenantMap) {
        $TenantMap = Get-CIPPAzDataTableEntity @ReplaceTable -Filter "PartitionKey eq '$($Tenant.defaultDomainName)'" -ErrorAction Stop
    }

    foreach ($Var in $TenantMap) {
        $Variables[$Var.RowKey] = @{
            Value       = $Var.Value
            Description = $Var.Description
            Scope       = 'Tenant'
        }
    }

    return $Variables
}
