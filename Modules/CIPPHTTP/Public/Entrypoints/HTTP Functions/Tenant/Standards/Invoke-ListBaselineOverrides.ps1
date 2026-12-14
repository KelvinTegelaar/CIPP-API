function Invoke-ListBaselineOverrides {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Baselines.Read
    .SYNOPSIS
        List tenant overrides
    .DESCRIPTION
        Lists the tenant overrides stored for one tenant as they are configured: the variable values
        that replace what the baselines apply, whether the override remediates and alerts, its reason
        and its expiry. Read from the stored override on every call, so a new or changed override
        shows before the next baseline run.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Query.tenantFilter
    # Limits the list to one standard, instance key included (ConditionalAccessTemplate#<id>)
    $Standard = $Request.Query.standard
    if (-not $TenantFilter) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'tenantFilter is required' }
            })
    }

    try {
        $Tenant = @(Get-Tenants -TenantFilter $TenantFilter -IncludeErrors)[0]
        $TenantKeys = @($Tenant.customerId, $Tenant.defaultDomainName, $Tenant.initialDomainName, $TenantFilter)
        $Table = Get-CippTable -tablename 'Baselines'
        $Filter = "PartitionKey eq 'standardItem' and scope eq 'tenant' and templateId eq ''"
        if ($Standard) { $Filter = "$Filter and standardName eq '$(ConvertTo-CIPPODataFilterValue -Value $Standard)'" }
        $Body = foreach ($Row in Get-CIPPAzDataTableEntity @Table -Filter $Filter -ErrorAction Stop) {
            if (-not $Row -or $Row.scopeId -notin $TenantKeys) { continue }
            [PSCustomObject]@{
                id               = $Row.RowKey
                standardName     = $Row.standardName
                variables        = if ($Row.expectedValue) { [CIPP.CippJson]::ConvertFromJson($Row.expectedValue) } else { [PSCustomObject]@{} }
                remediateEnabled = [bool]$Row.remediateEnabled
                alertEnabled     = [bool]$Row.alertEnabled
                alertOnRemediate = [bool]$Row.alertOnRemediate
                reason           = $Row.reason
                expires          = $Row.expires
                updatedBy        = $Row.updatedBy
                updatedAt        = $Row.updatedAt
            }
        }
        $Body = @($Body)
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to list tenant overrides: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Request.Headers -API 'ListBaselineOverrides' -tenant $TenantFilter -message $Result -Sev 'Error' -LogData $ErrorMessage
        $Body = @{ Results = $Result }
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
