function Set-CIPPBecReport {
    <#
    .SYNOPSIS
        Writes or updates a BEC run: the row in the BecReports table and, optionally, its results row.
    .DESCRIPTION
        One row per run (PartitionKey = tenant default domain, RowKey = case id) holds the small,
        listable metadata - user, status, scope, score, timestamps, containment history, evidence
        export records. The full results payload goes to its own row in the BecResults table (same
        keys) so history lists never read megabytes of JSON; the large-entity writer splits an
        oversized payload across part rows transparently and cleans stale parts up when a rewritten
        payload shrinks. Row properties are merged (UpsertMerge): a status/score update does not
        clobber the containment history another request appended, and null values are dropped
        before the write. Everything lives in table storage; nothing is written to blobs.
    .PARAMETER TenantFilter
        Tenant default domain name.
    .PARAMETER CaseId
        The run's case id.
    .PARAMETER Properties
        Hashtable of row properties to set/merge (Status, Score, Level, UserId, ...).
    .PARAMETER Results
        When supplied, serialised to JSON and written to the run's BecResults row (replace).
    .PARAMETER Replace
        Replace the whole run row instead of merging (used when a run is first created).
    .PARAMETER Kind
        BEC (the BecReports and BecResults tables) or NHI, a non-human identity investigation (NhiReports and
        NhiResults).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$TenantFilter,
        [Parameter(Mandatory = $true)][string]$CaseId,
        [hashtable]$Properties = @{},
        $Results,
        [switch]$Replace,
        [ValidateSet('BEC', 'NHI')][string]$Kind = 'BEC'
    )
    $TablePrefix = if ($Kind -eq 'NHI') { 'Nhi' } else { 'Bec' }
    $Lookup = Get-CIPPTenantLookup
    $Tenant = $Lookup["$TenantFilter"]
    $PartitionKey = if ($Tenant.customerId) { [string]$Tenant.customerId } else { [string]$TenantFilter }

    $Table = Get-CIPPTable -TableName "$($TablePrefix)Reports"
    if (-not $Replace -and $Tenant.customerId) {
        $SafeCaseId = $CaseId -replace "'", "''"
        $Existing = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$($PartitionKey -replace "'", "''")' and RowKey eq '$SafeCaseId'" -Property PartitionKey, RowKey | Select-Object -First 1
        if (-not $Existing) {
            $Seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            [void]$Seen.Add($PartitionKey)
            foreach ($Candidate in @($Tenant.defaultDomainName, $Tenant.initialDomainName, $TenantFilter)) {
                if (-not $Candidate -or -not $Seen.Add([string]$Candidate)) { continue }
                $Legacy = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$(([string]$Candidate) -replace "'", "''")' and RowKey eq '$SafeCaseId'" -Property PartitionKey, RowKey | Select-Object -First 1
                if ($Legacy) { $PartitionKey = [string]$Legacy.PartitionKey; break }
            }
        }
    }

    $Entity = @{
        PartitionKey = $PartitionKey
        RowKey       = [string]$CaseId
    }
    foreach ($Key in $Properties.Keys) {
        $Value = $Properties[$Key]
        if ($null -eq $Value) { continue }
        # Table properties are scalars; anything structured is stored as compact JSON.
        if ($Value -is [string] -or $Value -is [bool] -or $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [datetime] -or $Value -is [guid]) {
            $Entity[$Key] = $Value
        } else {
            $Entity[$Key] = [string](ConvertTo-Json -InputObject $Value -Depth 15 -Compress)
        }
    }

    if ($PSBoundParameters.ContainsKey('Results') -and $null -ne $Results) {
        $Json = [CIPP.CippJson]::ToJson($Results, 15)
        if ($null -eq $Json) { throw "BEC results for $CaseId hold a value that cannot be written as JSON" }
        $ResultsTable = Get-CIPPTable -TableName "$($TablePrefix)Results"
        if ($PSCmdlet.ShouldProcess("$TenantFilter/$CaseId", 'Write BEC results row')) {
            Add-CIPPAzDataTableEntity @ResultsTable -Entity @{
                PartitionKey = $PartitionKey
                RowKey       = [string]$CaseId
                Results      = $Json
            } -Force
        }
    }

    if ($PSCmdlet.ShouldProcess("$TenantFilter/$CaseId", 'Write BEC run row')) {
        if ($Replace) {
            Add-CIPPAzDataTableEntity @Table -Entity $Entity -Force
        } else {
            Add-CIPPAzDataTableEntity @Table -Entity $Entity -OperationType UpsertMerge
        }
    }
    return $Entity
}
