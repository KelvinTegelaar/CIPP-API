function Invoke-RemoveIntegratedAppTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.IntegratedApps.ReadWrite
    .SYNOPSIS
        Remove an Integrated app template
    .DESCRIPTION
        Deletes an Integrated app template and its uploaded app package. Apps already deployed to tenants stay deployed.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Headers = $Request.Headers
    $APIName = $Request.Params.CIPPEndpoint
    $ID = "$($Request.Body.ID ?? $Request.Query.ID)"
    $ParsedId = [guid]::Empty

    if (-not (Test-CippTemplateWriteAccess)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = 'Roles limited to specific tenants cannot change or remove shared templates.' } })
    }
    if (-not $ID -or -not [guid]::TryParse($ID, [ref]$ParsedId)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'ID is required' } })
    }

    $Table = Get-CippTable -tablename 'templates'
    $Entity = $null
    foreach ($Row in (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'IntegratedAppTemplate' and RowKey eq '$ParsedId'")) { $Entity = $Row }
    if (-not $Entity) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::NotFound; Body = @{ Results = 'Template not found' } })
    }

    try {
        $Template = $Entity.JSON | ConvertFrom-Json -Depth 10
        Remove-CIPPAzDataTableEntity @Table -Entity @{ PartitionKey = 'IntegratedAppTemplate'; RowKey = "$ParsedId" } -Force
        if ($Template.custom.packageId) {
            $PackageTable = Get-CippTable -tablename 'IntegratedAppPackages'
            Remove-CIPPAzDataTableEntity @PackageTable -Entity @{ PartitionKey = 'Package'; RowKey = "$($Template.custom.packageId)" } -Force
        }
        $Result = "Removed integrated app template '$($Template.displayName)'"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to remove integrated app template: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
