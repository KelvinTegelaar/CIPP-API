
Function Invoke-ListDomainAnalyser {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Tenant.DomainAnalyser.Read
    .DESCRIPTION
        Lists domain analysis results (SPF, DKIM, DMARC, DNSSEC) for tenant domains.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter

    # Set to true to read the latest analysis results instead of a recently cached copy
    $SkipCache = $Request.Query.InvalidateCIPPCache -eq $true

    $Results = Get-CIPPDomainAnalyser -TenantFilter $TenantFilter -SkipCache:$SkipCache

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = @($Results)
        })
}
