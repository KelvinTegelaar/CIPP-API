Function Invoke-ListDlpCompliancePolicyTemplates {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Security.DlpCompliancePolicy.Read
    .DESCRIPTION
        Lists saved DLP compliance policy templates for deploying standardized DLP configurations.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $Table = Get-CippTable -tablename 'templates'
    $Filter = "PartitionKey eq 'DlpCompliancePolicyTemplate'"
    $Templates = (Get-CIPPAzDataTableEntity @Table -Filter $Filter) | ForEach-Object {
        $GUID = $_.RowKey
        $data = try { ConvertFrom-CIPPDlpTemplateEntity -Entity $_ -ErrorAction Stop } catch {
            Write-LogMessage -headers $Request.Headers -API $Request.Params.CIPPEndpoint -message "Skipped DLP template $($GUID): $($_.Exception.Message)" -sev Warning
        }
        if ($null -eq $data) { return }
        $data | Add-Member -NotePropertyName 'GUID' -NotePropertyValue $GUID -Force
        $data
    }

    if ($Request.Query.ID) { $Templates = $Templates | Where-Object -Property GUID -EQ $Request.Query.ID }

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = @($Templates)
        })

}
