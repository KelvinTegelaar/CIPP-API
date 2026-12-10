function Invoke-RemoveRemoteDomainTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Exchange.RemoteDomain.ReadWrite
    .DESCRIPTION
        Deletes a saved remote domain template. Remote domains already deployed from it are not changed.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    if (-not (Test-CippTemplateWriteAccess)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = 'Roles limited to specific tenants cannot change or remove shared templates.' } })
    }

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    # GUID of the template to delete.
    $ID = $Request.Body.ID
    if ([string]::IsNullOrWhiteSpace($ID)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'ID is required' } })
    }

    try {
        $Table = Get-CippTable -tablename 'templates'
        $SafeID = ConvertTo-CIPPODataFilterValue -Value $ID -Type Guid
        $Row = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'RemoteDomainTemplate' and RowKey eq '$SafeID'" -Property PartitionKey, RowKey
        if (-not $Row) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::NotFound; Body = @{ Results = "Remote domain template $ID was not found." } })
        }
        Remove-CIPPAzDataTableEntity -Force @Table -Entity $Row
        $Result = "Removed remote domain template $ID."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to remove remote domain template $($ID): $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
