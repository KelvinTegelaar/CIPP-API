Function Invoke-ListSharedMailboxStatistics {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Exchange.Mailbox.Read
    .DESCRIPTION
        Lists shared mailboxes and their usage statistics for a tenant.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    # XXX Seems like an unused endpoint? -Bobby

    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.TenantFilter
    try {
        $SharedMailboxes = New-GraphGetRequest -uri "https://outlook.office365.com/adminapi/beta/$($tenantFilter)/Mailbox?RecipientTypeDetails=sharedmailbox" -Tenantid $tenantFilter -scope ExchangeOnline
        $Requests = foreach ($Mailbox in $SharedMailboxes) {
            @{ CmdletInput = @{ CmdletName = 'Get-MailboxStatistics'; Parameters = @{ Identity = $Mailbox.GUID } } }
        }
        # Exchange runs a $batch's cmdlets one after another, so each goes in its own batch, several at once
        $GraphRequest = if ($Requests) {
            foreach ($Stats in (New-ExoBulkRequest -tenantid $TenantFilter -cmdletArray @($Requests) -BatchSize 1 -MaxConcurrency 10)) {
                # A mailbox whose statistics fail is left out, as before
                if (-not $Stats.error) { $Stats }
            }
        }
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
