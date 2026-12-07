function Invoke-ListMFAUsers {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Identity.User.Read
    .DESCRIPTION
        Lists users and their MFA registration status for a tenant. Supports UseReportDB=true to read the reporting database cache; AllTenants always reads the cache. When manualPagination is also set, one page is returned per request as { Results, Metadata } with a continuation token in Metadata.nextLink.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter
    # Serve from the reporting database cache instead of live Graph. AllTenants always reads the cache.
    $UseReportDB = $Request.Query.UseReportDB -eq $true -or $TenantFilter -eq 'AllTenants'
    # Return one page per request as { Results, Metadata } with a continuation token in Metadata.nextLink; cached reads only.
    $ManualPagination = $Request.Query.manualPagination -and [System.Convert]::ToBoolean($Request.Query.manualPagination)
    try {
        # If UseReportDB is specified, retrieve from report database
        if ($UseReportDB) {
            try {
                if ($ManualPagination) {
                    # Rows per page, clamped between 250 and 10000. Defaults to 5000.
                    $PageSize = 5000
                    if ($Request.Query.PageSize -as [int]) {
                        $PageSize = [Math]::Min([Math]::Max([int]$Request.Query.PageSize, 250), 10000)
                    }
                    # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                    $Page = Get-CIPPMFAStateReport -TenantFilter $TenantFilter -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -ErrorAction Stop
                    $Metadata = @{}
                    if ($Page.NextToken) { $Metadata.nextLink = $Page.NextToken }
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::OK
                            Body       = [PSCustomObject]@{
                                Results  = @($Page.Items)
                                Metadata = $Metadata
                            }
                        })
                }
                $GraphRequest = Get-CIPPMFAStateReport -TenantFilter $TenantFilter -ErrorAction Stop
                $StatusCode = [HttpStatusCode]::OK
            } catch {
                Write-Information "Error retrieving MFA state from report database: $($_.Exception.Message)"
                $StatusCode = [HttpStatusCode]::InternalServerError
                $GraphRequest = $_.Exception.Message
            }

            return ([HttpResponseContext]@{
                    StatusCode = $StatusCode
                    Body       = @($GraphRequest)
                })
        }

        $GraphRequest = Get-CIPPMFAState -TenantFilter $TenantFilter
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = [HttpStatusCode]::InternalServerError
        $GraphRequest = $ErrorMessage
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($GraphRequest)
        })


}
