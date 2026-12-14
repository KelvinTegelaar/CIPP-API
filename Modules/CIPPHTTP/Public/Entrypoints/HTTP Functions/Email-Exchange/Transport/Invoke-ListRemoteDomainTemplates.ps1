function Invoke-ListRemoteDomainTemplates {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Exchange.RemoteDomain.Read
    .DESCRIPTION
        Lists the saved remote domain templates that can be deployed to tenants.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Table = Get-CippTable -tablename 'templates'
    $Filter = "PartitionKey eq 'RemoteDomainTemplate'"
    # GUID of a single template to return.
    if ($Request.Query.ID) {
        $Filter += " and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Query.ID -Type Guid)'"
    }

    $Templates = foreach ($Row in Get-CIPPAzDataTableEntity @Table -Filter $Filter) {
        $Template = try { [CIPP.CippJson]::ConvertFromJson($Row.JSON, $null) } catch { continue }
        $Template.PSObject.Properties.Add([psnoteproperty]::new('GUID', $Row.RowKey))
        $Template
    }

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = @($Templates | Sort-Object -Property Name)
        })
}
