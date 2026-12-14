Function Invoke-ExecDeleteGDAPRoleMapping {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.Relationship.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers



    $Table = Get-CIPPTable -TableName 'GDAPRoles'
    $GroupId = $Request.Query.GroupId ?? $Request.Body.GroupId
    try {
        $Filter = "PartitionKey eq 'Roles' and RowKey eq '{0}'" -f (ConvertTo-CIPPODataFilterValue -Value $GroupId)
        $Entity = Get-CIPPAzDataTableEntity @Table -Filter $Filter
        Remove-CIPPAzDataTableEntity -Force @Table -Entity $Entity
        $Results = [pscustomobject]@{'Results' = 'Success. GDAP relationship mapping deleted' }
        Write-LogMessage -headers $Headers -API $APIName -message "GDAP relationship mapping deleted for $($GroupId)" -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK

    } catch {
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message "Failed to delete GDAP relationship mapping for $($GroupId): $($_.Exception.Message)" -Sev 'Error' -LogData (Get-CippException -Exception $_)
        $Results = [pscustomobject]@{'Results' = "Failed. $($_.Exception.Message)" }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Results
        })

}
