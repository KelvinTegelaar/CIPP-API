function Get-CIPPIntuneReportRows {
    <#
    .SYNOPSIS
        Reads every row of an Intune report action (deviceManagement/reports/get*).
    .DESCRIPTION
        The report actions answer a POST with a column schema plus positional value arrays and page
        with top/skip. This walks the pages and returns one object per row, keyed by column name.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$TenantFilter,
        [Parameter(Mandatory)]$Uri,
        $Filter = '',
        $Select = @(),
        $OrderBy = @('PolicyName'),
        [int]$PageSize = 500,
        # Stop paging once this many rows are read; 0 reads every row
        [int]$MaxRows = 0
    )

    $Rows = [System.Collections.Generic.List[object]]::new()
    $Skip = 0
    do {
        $Body = @{
            top     = if ($MaxRows -gt 0) { [Math]::Min($PageSize, $MaxRows - $Skip) } else { $PageSize }
            skip    = $Skip
            select  = @($Select)
            orderBy = @($OrderBy)
            search  = ''
            filter  = $Filter
        } | ConvertTo-Json -Compress -Depth 5
        $Page = New-GraphPOSTRequest -uri $Uri -tenantid $TenantFilter -body $Body
        if ($Page -is [string]) { $Page = $Page | ConvertFrom-Json }

        $Columns = @($Page.Schema.Column)
        foreach ($Values in @($Page.Values)) {
            if ($MaxRows -gt 0 -and $Rows.Count -ge $MaxRows) { break }
            $Row = [ordered]@{}
            for ($Index = 0; $Index -lt $Columns.Count; $Index++) {
                $Row[$Columns[$Index]] = $Values[$Index]
            }
            $Rows.Add([PSCustomObject]$Row)
        }
        # Intune caps a page at 50 rows whatever top asks for, so step by what came back
        $Received = @($Page.Values).Count
        $Skip = $Skip + $Received
    } while ($Received -gt 0 -and $Skip -lt [int]$Page.TotalRowCount -and ($MaxRows -le 0 -or $Skip -lt $MaxRows))
    , @($Rows)
}
