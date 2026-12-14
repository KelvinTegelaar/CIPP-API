function Remove-CIPPEnrollmentTimeDeviceMembershipMarker {
    <#
    .SYNOPSIS
        Forgets the enrollment-time device group recorded against a Device Preparation policy.
    .DESCRIPTION
        Called when a policy is deleted for recreation: the recreated profile gets a new id, so a
        marker left behind under the old one would answer for a policy that no longer exists.
        Markers are removed from the customerId partition and any legacy domain partition. A marker
        that cannot be removed does not fail the recreation, and a policy without a marker is not
        an error. Table errors are non-terminating, so they only reach the catch with -ErrorAction Stop.
    .PARAMETER PolicyId
        The configuration policy id being deleted.
    .PARAMETER TenantFilter
        The tenant the policy belongs to.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PolicyId,
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter
    )

    try {
        $Table = Get-CIPPTable -TableName 'EnrollmentTimeMembershipTargets'
        $SafePolicyId = $PolicyId -replace "'", "''"
        $Markers = @(foreach ($Key in (Get-CIPPTenantPartitionKey -TenantFilter $TenantFilter).All) {
                foreach ($Row in @(Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$($Key -replace "'", "''")' and RowKey eq '$SafePolicyId'")) {
                    if ($Row) { $Row }
                }
            })
        if ($Markers.Count -gt 0 -and $PSCmdlet.ShouldProcess($PolicyId, 'Remove enrollment time device membership marker')) {
            foreach ($Marker in $Markers) {
                Remove-AzDataTableEntity @Table -Entity $Marker -Force -ErrorAction Stop
            }
        }
    } catch {
        Write-Information "Could not remove the enrollment time device membership marker for policy $PolicyId : $($_.Exception.Message)"
    }
}
