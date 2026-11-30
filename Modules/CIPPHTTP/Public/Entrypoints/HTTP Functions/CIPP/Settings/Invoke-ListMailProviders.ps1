function Invoke-ListMailProviders {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.Core.Read
    .DESCRIPTION
        Lists the mail providers the Domain Analyser can detect from MX records, plus Unknown for domains that match none.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    try {
        $Providers = [System.Collections.Generic.List[object]]::new()
        foreach ($Provider in @(Get-MailProvider)) {
            $Providers.Add([pscustomobject]@{ Name = $Provider.Name; Source = $Provider.Source })
        }
        # The Domain Analyser stores Unknown when no provider matches, so it is selectable too
        $Providers.Add([pscustomobject]@{ Name = 'Unknown'; Source = 'BuiltIn' })
        $Body = @($Providers | Sort-Object -Property Name)
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Body = @{ Results = "Failed to list mail providers: $($ErrorMessage.NormalizedError)" }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
