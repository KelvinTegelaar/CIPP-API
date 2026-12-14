function Invoke-EditRemoteDomain {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Exchange.RemoteDomain.ReadWrite
    .DESCRIPTION
        Updates the remote domain that covers a domain name in one tenant. A DomainName of * updates the Default remote domain. Settings left out of the body are not changed.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Body.tenantFilter

    # Domain name of the remote domain to update, such as contoso.com. * is the Default remote domain.
    if ([string]::IsNullOrWhiteSpace($Request.Body.DomainName)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'DomainName is required' } })
    }
    if ([string]::IsNullOrWhiteSpace($TenantFilter)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'tenantFilter is required' } })
    }

    try {
        $Result = Set-CIPPRemoteDomain -TenantFilter $TenantFilter -Settings $Request.Body -APIName $APIName -Headers $Headers -ExistingOnly
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Could not update remote domain $($Request.Body.DomainName). $($ErrorMessage.NormalizedError)"
        $Severity = if ([int]$StatusCode -lt 500) { 'Warning' } else { 'Error' }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev $Severity -LogData $ErrorMessage
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
