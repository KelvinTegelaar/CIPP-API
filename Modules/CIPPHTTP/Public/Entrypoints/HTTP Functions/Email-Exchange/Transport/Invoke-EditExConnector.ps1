function Invoke-EditExConnector {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Exchange.Connector.ReadWrite
    .DESCRIPTION
        Enables or disables an Exchange Online connector (State), or updates its settings with the connector fields supplied in the body.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    $ConnectorState = $Request.Query.State ?? $Request.Body.State
    $Guid = $Request.Query.GUID ?? $Request.Body.GUID
    # Inbound or Outbound
    $Type = $Request.Query.Type ?? $Request.Body.Type

    if ([string]::IsNullOrWhiteSpace($Guid)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'GUID is required' } })
    }
    if ($Type -notin @('Inbound', 'Outbound')) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Type must be Inbound or Outbound' } })
    }

    $Params = @{ Identity = $Guid }
    if ($ConnectorState) {
        $Params.Enabled = $ConnectorState -eq 'Enable'
        $Message = "Set Connector $($Guid) to $($ConnectorState)"
    } else {
        $ListFields = @('SenderDomains', 'SenderIPAddresses', 'EFSkipIPs', 'EFUsers', 'RecipientDomains', 'SmartHosts', 'AssociatedAcceptedDomains', 'TrustedOrganizations')
        if ($Type -eq 'Inbound') {
            $Fields = @('Name', 'Comment', 'Enabled', 'ConnectorType', 'SenderDomains', 'SenderIPAddresses', 'RequireTls', 'TlsSenderCertificateName', 'RestrictDomainsToIPAddresses', 'RestrictDomainsToCertificate', 'TreatMessagesAsInternal', 'EFSkipLastIP', 'EFSkipIPs', 'EFUsers', 'AssociatedAcceptedDomains', 'TrustedOrganizations')
        } else {
            $Fields = @('Name', 'Comment', 'Enabled', 'ConnectorType', 'RecipientDomains', 'UseMXRecord', 'SmartHosts', 'TlsSettings', 'TlsDomain', 'RouteAllMessagesViaOnPremises', 'IsTransportRuleScoped', 'CloudServicesMailEnabled', 'TestMode', 'AllAcceptedDomains', 'SenderRewritingEnabled', 'MtaStsMode', 'SmtpDaneMode')
        }
        $BodyProperties = $Request.Body.PSObject.Properties
        foreach ($Field in $Fields) {
            if ($null -eq $BodyProperties) { break }
            $Property = $BodyProperties[$Field]
            if ($null -eq $Property) { continue }
            $Value = $Property.Value
            # An emptied list is sent as an empty array so Exchange clears it.
            if ($Field -in $ListFields) {
                $Params[$Field] = [string[]]@(foreach ($Item in @($Value)) { if (-not [string]::IsNullOrWhiteSpace($Item)) { "$Item".Trim() } })
            } elseif ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value)) {
                $Params[$Field] = $null
            } else {
                $Params[$Field] = $Value
            }
        }
        if ($Params.Count -eq 1) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Provide State or at least one connector setting to change' } })
        }
        if ($Params.ContainsKey('Name') -and [string]::IsNullOrWhiteSpace($Params.Name)) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Connector name cannot be empty' } })
        }
        $Message = "Updated $Type connector $($Params.Name ?? $Guid)"
    }

    try {
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet "Set-$($Type)Connector" -cmdParams $Params -UseSystemMailbox $true
        $Result = $Message
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to update connector $($Guid): $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
