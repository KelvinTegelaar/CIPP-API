function Get-CIPPAsyncDeployment {
    <#
    .SYNOPSIS
    Get the status rows of an async deployment job

    .DESCRIPTION
    Returns all CacheAsyncDeployments rows for a job id with the Steps JSON parsed, in the
    shape the frontend jobProgress option of CippApiResults renders (Name, Status, Steps,
    Logs).

    .PARAMETER JobId
    The deployment job id

    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$JobId
    )

    $Table = Get-CIPPTable -TableName 'CacheAsyncDeployments'
    $SafeJobId = $JobId -replace "'", "''"
    $Rows = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$SafeJobId'"

    @(foreach ($Row in $Rows) { ConvertTo-CIPPAsyncDeploymentRow -Row $Row })
}
