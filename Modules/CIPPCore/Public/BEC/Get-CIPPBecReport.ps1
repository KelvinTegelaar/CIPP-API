function Get-CIPPBecReport {
    <#
    .SYNOPSIS
        Reads BEC run rows from the BecReports table, optionally with the results payload.
    .DESCRIPTION
        Without -CaseId, lists the run rows for a tenant (or every tenant with -TenantFilter AllTenants),
        optionally narrowed to one user - metadata only, newest first. With -CaseId, returns that
        single run and, when -IncludeResults is set, fetches the run's row from the BecResults table
        (reassembled from its part rows when the payload was split for size) and attaches the parsed
        payload as the Results property. Everything comes from table storage.
    .PARAMETER TenantFilter
        Tenant default domain name, or AllTenants.
    .PARAMETER CaseId
        A specific run.
    .PARAMETER UserId
        Narrow the list to one user's runs.
    .PARAMETER IncludeResults
        Fetch and attach the results payload (single run only).
    .PARAMETER ServicePrincipalId
        Narrow the list to one service principal's runs (NHI).
    .PARAMETER Kind
        BEC (BecReports, BecResults) or NHI, a non-human identity investigation (NhiReports, NhiResults).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$TenantFilter,
        [string]$CaseId,
        [string]$UserId,
        [switch]$IncludeResults,
        [string]$ServicePrincipalId,
        [ValidateSet('BEC', 'NHI')][string]$Kind = 'BEC'
    )

    $TablePrefix = if ($Kind -eq 'NHI') { 'Nhi' } else { 'Bec' }
    $Table = Get-CIPPTable -TableName "$($TablePrefix)Reports"
    $Lookup = Get-CIPPTenantLookup

    $ExtraClauses = [System.Collections.Generic.List[string]]::new()
    if ($CaseId) {
        $ExtraClauses.Add("RowKey eq '$($CaseId -replace "'", "''")'")
    }
    if ($UserId) {
        $ExtraClauses.Add("UserId eq '$($UserId -replace "'", "''")'")
    }
    if ($ServicePrincipalId) {
        $ExtraClauses.Add("ServicePrincipalId eq '$($ServicePrincipalId -replace "'", "''")'")
    }

    if ($TenantFilter -eq 'AllTenants') {
        $Rows = if ($ExtraClauses.Count -gt 0) {
            Get-CIPPAzDataTableEntity @Table -Filter ($ExtraClauses -join ' and ')
        } else {
            Get-CIPPAzDataTableEntity @Table
        }
    } else {
        $Tenant = $Lookup["$TenantFilter"]
        $PartitionKeys = [System.Collections.Generic.List[string]]::new()
        $SeenKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($Candidate in @($Tenant.customerId, $Tenant.defaultDomainName, $Tenant.initialDomainName, $TenantFilter)) {
            if ($Candidate -and $SeenKeys.Add([string]$Candidate)) { $PartitionKeys.Add([string]$Candidate) }
        }
        $Found = [System.Collections.Generic.List[object]]::new()
        $SeenCases = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($Key in $PartitionKeys) {
            $Clauses = [System.Collections.Generic.List[string]]::new()
            $Clauses.Add("PartitionKey eq '$($Key -replace "'", "''")'")
            foreach ($Extra in $ExtraClauses) { $Clauses.Add($Extra) }
            foreach ($Item in @(Get-CIPPAzDataTableEntity @Table -Filter ($Clauses -join ' and '))) {
                if ($Item -and $SeenCases.Add([string]$Item.RowKey)) { $Found.Add($Item) }
            }
            if ($CaseId -and $Found.Count -gt 0) { break }
        }
        $Rows = $Found
    }

    $Rows = @($Rows | Where-Object { $_ } | Sort-Object -Property RowKey -Descending)
    foreach ($Row in $Rows) {
        foreach ($JsonProp in @('Containment')) {
            if ($Row.PSObject.Properties[$JsonProp] -and $Row.$JsonProp -is [string] -and $Row.$JsonProp) {
                # @() because ConvertFrom-Json unrolls a JSON array: a one-entry history would come back as a bare object
                try { $Row.$JsonProp = @($Row.$JsonProp | ConvertFrom-Json -ErrorAction Stop) } catch { Write-Verbose "BEC run $($Row.RowKey): $JsonProp is not valid JSON, leaving it as text" }
            }
        }
        $RowTenant = $Lookup["$($Row.PartitionKey)"]
        $TenantDisplay = if ($RowTenant.defaultDomainName) { [string]$RowTenant.defaultDomainName } else { [string]$Row.PartitionKey }
        $Row | Add-Member -NotePropertyName 'CaseId' -NotePropertyValue $Row.RowKey -Force
        $Row | Add-Member -NotePropertyName 'Tenant' -NotePropertyValue $TenantDisplay -Force
    }
    if ($CaseId) {
        $Row = $Rows | Select-Object -First 1
        # Only a completed run has a results payload; a queued, running or failed run has nothing
        # to attach and must not be treated as broken.
        if ($Row -and $IncludeResults -and $Row.Status -eq 'Completed') {
            $ResultsTable = Get-CIPPTable -TableName "$($TablePrefix)Results"
            $ResultsRow = Get-CIPPAzDataTableEntity @ResultsTable -Filter "PartitionKey eq '$($Row.PartitionKey -replace "'", "''")' and RowKey eq '$($Row.RowKey -replace "'", "''")'" | Select-Object -First 1
            if ($ResultsRow -and $ResultsRow.Results) {
                $Row | Add-Member -NotePropertyName 'Results' -NotePropertyValue ([string]$ResultsRow.Results | ConvertFrom-Json -Depth 20) -Force
            } else {
                throw "The results payload for case $CaseId was not found in the $($TablePrefix)Results table"
            }
        }
        return $Row
    }
    return $Rows
}
