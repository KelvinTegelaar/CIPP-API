function New-CIPPDbRequest {
    <#
    .SYNOPSIS
        Query the CIPP Reporting database by partition key

    .DESCRIPTION
        Retrieves data from the CippReportingDB table filtered by partition key (tenant).

        Rows are parsed by CIPP.CippJson (System.Text.Json), not ConvertFrom-Json — see .NOTES.
        Most callers should use Get-CIPPTestData instead, which adds the shared cache and applies
        the per-type field manifest automatically. Call this directly only to bypass both.

    .PARAMETER TenantFilter
        The tenant domain or GUID to filter by (used as partition key)

    .PARAMETER Type
        Optional. The data type to filter by (e.g., Users, Groups, Devices)

    .PARAMETER Fields
        Optional. Keep only these top-level fields on each returned record; everything else is
        skipped without being materialized. A retained field keeps its ENTIRE subtree — projection
        never reaches inside a kept value, so `$p.conditions.users.includeRoles` only requires
        'conditions'. Omit to return every field. Matching is case-insensitive.

        This is the only memory lever, but its value depends entirely on which fields you keep: it
        pays where records are large and the read-set is small, and buys almost nothing where the
        retained subtrees are most of the payload. Measure before assuming a win.

    .NOTES
        Backed by CIPP.CippJson (System.Text.Json). Output is PSCustomObject with
        ConvertFrom-Json's [DateTime] coercion and Int64 number semantics preserved deliberately,
        so this is a drop-in replacement for every existing caller. Matching those semantics costs
        nothing measurable — do not reintroduce divergence to save a branch.

        Unparseable rows are skipped rather than thrown, matching the -ErrorAction SilentlyContinue
        on the ConvertFrom-Json this replaced. A row whose Data is a JSON array returns object[],
        which PowerShell unrolls into the output stream — the same shape the old pipeline produced.

        Without -Fields the parser alone is modestly faster and allocates less, but retains the
        same live bytes — the parser was never the memory cost. Only -Fields reduces footprint.

        Benchmark on production's runtime (PowerShell 7.6 / .NET 10, Linux container).
        System.Text.Json timings differ enough on newer runtimes to invert conclusions;
        allocation numbers are runtime-insensitive.

    .EXAMPLE
        New-CIPPDbRequest -TenantFilter 'contoso.onmicrosoft.com'

    .EXAMPLE
        New-CIPPDbRequest -TenantFilter 'contoso.onmicrosoft.com' -Type 'Users'

    .EXAMPLE
        New-CIPPDbRequest -TenantFilter 'contoso.onmicrosoft.com' -Type 'Users' -Fields 'id','displayName'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [string]$TenantFilter,

        [Parameter(Mandatory = $false)]
        [string]$Type,

        [Parameter(Mandatory = $false)]
        [string[]]$Fields,

        # With -Type: read only the rows for these item ids (RowKey '<Type>-<id>') instead of the whole type
        [string[]]$Id,

        # Rows already read by an AllTenants caller; parsed instead of querying again
        [Parameter(DontShow = $true)]
        [object[]]$Rows,

        # Read and parse this many rows at a time, emitting records as each page is parsed
        [ValidateRange(1, 10000)]
        [int]$PageSize,

        [string]$TableName = 'CippReportingDB'
    )

    try {
        # Enforce tenant lock when running inside custom script execution
        if ($script:CIPPLockedTenant) {
            $TenantFilter = $script:CIPPLockedTenant
        }

        if ([string]::IsNullOrWhiteSpace($TenantFilter)) {
            throw 'TenantFilter is required.'
        }

        $Table = Get-CippTable -tablename $TableName

        if (-not $script:CIPPDbRequestTenantCache) {
            $script:CIPPDbRequestTenantCache = @{}
        }
        $CacheNow = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $CachedTenant = $script:CIPPDbRequestTenantCache[$TenantFilter]
        # The cache is shared by every request on this worker, so a scoped caller only reuses an entry for a tenant it may see.
        # Plain assignment: an if-expression unwraps an empty (deny-all) scope to $null, which reads as unrestricted.
        $Scope = $null
        if ($script:CippAllowedTenantsStorage) { $Scope = $script:CippAllowedTenantsStorage.Value }
        if ($CachedTenant -and ($CacheNow - $CachedTenant.Timestamp) -lt 300 -and ($null -eq $Scope -or $Scope -contains $CachedTenant.CustomerId)) {
            $Tenant = $CachedTenant.DefaultDomain
        } else {
            $ResolvedTenant = @(Get-Tenants -TenantFilter $TenantFilter)[0]
            $Tenant = $ResolvedTenant.defaultDomainName
            if ($Tenant) {
                $script:CIPPDbRequestTenantCache[$TenantFilter] = @{ DefaultDomain = $Tenant; CustomerId = [string]$ResolvedTenant.customerId; Timestamp = $CacheNow }
            }
        }
        if (-not $Tenant) {
            if ($TenantFilter -eq $env:TenantID) {
                return $false
            }
            throw "Tenant '$TenantFilter' not found"
        }
        $SafeTenantFilter = ConvertTo-CIPPODataFilterValue -Value $Tenant -Type String
        $SafeTypeFilter = if ($Type) { ConvertTo-CIPPODataFilterValue -Value $Type -Type String } else { $null }

        if ($Type) {
            $Filter = "PartitionKey eq '{0}' and RowKey ge '{1}-' and RowKey lt '{1}.'" -f $SafeTenantFilter, $SafeTypeFilter
        } else {
            $Filter = "PartitionKey eq '{0}'" -f $SafeTenantFilter
        }

        $Projection = if ($Fields) { [string[]]$Fields } else { $null }
        if ($PageSize -and $Type -and -not $PSBoundParameters.ContainsKey('Rows') -and -not $PSBoundParameters.ContainsKey('Id')) {
            $Token = $null
            do {
                $Page = Get-CIPPPagedTableRows -Table $Table -PartitionKeys @($Tenant) -RowKeyGe "$Type-" -RowKeyLt "$Type." -PageSize $PageSize -ContinuationToken $Token
                $Token = $Page.NextToken
                foreach ($Row in $Page.Rows.Data) {
                    if ([string]::IsNullOrWhiteSpace($Row)) { continue }
                    try {
                        [CIPP.CippJson]::ConvertFromJson($Row, $Projection)
                    } catch {
                        Write-Information "Skipping unparseable CippReportingDB row for '$Tenant'/'$Type': $($_.Exception.Message)"
                    }
                }
                $Page = $null
            } while ($Token)
            return
        }

        $Results = if ($PSBoundParameters.ContainsKey('Rows')) {
            $Rows
        } elseif ($PSBoundParameters.ContainsKey('Id')) {
            if (-not $Type) { throw 'Type is required with Id.' }
            # Azure Table allows 15 comparisons per filter: the partition plus 14 row keys
            for ($i = 0; $i -lt $Id.Count; $i += 14) {
                $Keys = foreach ($ItemId in $Id[$i..([Math]::Min($i + 13, $Id.Count - 1))]) {
                    "RowKey eq '{0}'" -f (ConvertTo-CIPPODataFilterValue -Value "$Type-$ItemId" -Type String)
                }
                Get-CIPPAzDataTableEntity @Table -Filter ("PartitionKey eq '{0}' and ({1})" -f $SafeTenantFilter, ($Keys -join ' or '))
            }
        } else {
            Get-CIPPAzDataTableEntity @Table -Filter $Filter
        }

        # CippJson replaces `$Results.Data | ConvertFrom-Json`. A row whose Data is a JSON array
        # returns object[], which PowerShell unrolls into the output stream — the same shape the
        # pipeline produced before. Bad rows are skipped rather than thrown, matching the
        # -ErrorAction SilentlyContinue this replaced.
        $Output = foreach ($Row in $Results.Data) {
            if ([string]::IsNullOrWhiteSpace($Row)) { continue }
            try {
                [CIPP.CippJson]::ConvertFromJson($Row, $Projection)
            } catch {
                Write-Information "Skipping unparseable CippReportingDB row for '$Tenant'/'$Type': $($_.Exception.Message)"
            }
        }
        return $Output
    } catch {
        Write-LogMessage -API 'CIPPDbRequest' -tenant $TenantFilter -message "Failed to query database: $($_.Exception.Message)" -sev Error
        throw
    }
}
