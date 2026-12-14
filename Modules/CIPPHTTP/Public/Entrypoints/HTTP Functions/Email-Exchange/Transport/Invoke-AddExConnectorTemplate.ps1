Function Invoke-AddExConnectorTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Exchange.Connector.ReadWrite
    .DESCRIPTION
        Saves an Exchange connector template, either from a connector row or from a PowerShellCommand parameter set. GUID with PowerShellCommand overwrites that template.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Inbound or Outbound
    $Direction = $Request.Body.cippconnectortype
    $Command = $null
    if ($Request.Body.PowerShellCommand) {
        try {
            $Command = $Request.Body.PowerShellCommand | ConvertFrom-Json -ErrorAction Stop
        } catch {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'PowerShellCommand is not valid JSON' } })
        }
        if ($Direction -notin @('Inbound', 'Outbound')) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'cippconnectortype must be Inbound or Outbound' } })
        }
    }
    $Name = $Request.Body.name ?? $Command.name
    # Posted from the row action; without a name the template lists blank.
    if ([string]::IsNullOrWhiteSpace($Name)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Failed to create Connector Template: Connector template name is required but was not provided' } })
    }

    try {
        # GUID overwrites that template, honoured only alongside PowerShellCommand: a posted connector row carries the connector's own Guid.
        $IsUpdate = $Command -and -not [string]::IsNullOrWhiteSpace($Request.Body.GUID)
        $GUID = if ($IsUpdate) { "$($Request.Body.GUID)" } else { (New-Guid).GUID }
        if (-not (Test-CippTemplateWriteAccess -PartitionKey 'ExConnectorTemplate' -RowKey $GUID)) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = 'Roles limited to specific tenants cannot change or remove shared templates.' } })
        }
        if ($Command) {
            $JSON = $Command | Select-Object -Property * -ExcludeProperty GUID, cippconnectortype
        } else {
            $Select = if ($Direction -eq 'outbound') {
                @(
                    'name', 'AllAcceptedDomains', 'CloudServicesMailEnabled', 'Comment', 'Confirm', 'ConnectorSource', 'ConnectorType', 'Enabled', 'IsTransportRuleScoped', 'RecipientDomains', 'RouteAllMessagesViaOnPremises', 'SmartHosts', 'TestMode', 'TlsDomain', 'TlsSettings', 'UseMXRecord', 'MtaStsMode', 'SmtpDaneMode'
                )
            } else {
                @(
                    'name', 'SenderDomains', 'ConnectorSource', 'ConnectorType', 'EFSkipIPs', 'EFSkipLastIP', 'EFSkipMailGateway', 'EFTestMode', 'EFUsers', 'Enabled', 'RequireTls', 'RestrictDomainsToCertificate', 'RestrictDomainsToIPAddresses', 'ScanAndDropRecipients', 'SenderIPAddresses', 'TlsSenderCertificateName', 'TreatMessagesAsInternal', 'TrustedOrganizations', 'AssociatedAcceptedDomains', 'Comment'
                )
            }
            $JSON = ([pscustomobject]$Request.Body | Select-Object $Select) | ForEach-Object {
                $NonEmptyProperties = $_.psobject.Properties | Where-Object { $null -ne $_.Value } | Select-Object -ExpandProperty Name
                $_ | Select-Object -Property $NonEmptyProperties
            }
        }
        $JSON = ($JSON | Select-Object @{n = 'name'; e = { $Name } }, * -ExcludeProperty Name | ConvertTo-Json -Depth 10)
        $Table = Get-CippTable -tablename 'templates'
        $Table.Force = $true
        Add-CIPPAzDataTableEntity @Table -Entity @{
            JSON         = "$JSON"
            RowKey       = "$GUID"
            direction    = $Direction
            PartitionKey = 'ExConnectorTemplate'
        }
        $Verb = if ($IsUpdate) { 'updated' } else { 'created' }
        $Result = "Successfully $Verb Connector Template: $Name with GUID $GUID"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to save Connector Template: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{Results = $Result }
        })

}
