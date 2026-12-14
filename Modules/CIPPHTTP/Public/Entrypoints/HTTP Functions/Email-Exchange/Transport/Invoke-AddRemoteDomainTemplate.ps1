function Invoke-AddRemoteDomainTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Exchange.RemoteDomain.ReadWrite
    .DESCRIPTION
        Saves a remote domain template from a remote domain row or from the template form. GUID overwrites that template.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Domain the template applies to, such as contoso.com. * targets the Default remote domain.
    if ([string]::IsNullOrWhiteSpace($Request.Body.DomainName)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'DomainName is required' } })
    }

    $Guid = [guid]::Empty
    if (-not [string]::IsNullOrWhiteSpace($Request.Body.TemplateGUID) -and -not [guid]::TryParse("$($Request.Body.TemplateGUID)", [ref]$Guid)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'TemplateGUID must be a GUID' } })
    }

    # Template to overwrite. Only read from TemplateGUID: a posted remote domain row carries the domain's own Guid.
    $GUID = if ([string]::IsNullOrWhiteSpace($Request.Body.TemplateGUID)) { (New-Guid).Guid } else { "$($Request.Body.TemplateGUID)" }
    if (-not (Test-CippTemplateWriteAccess -PartitionKey 'RemoteDomainTemplate' -RowKey $Request.Body.TemplateGUID)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = 'Roles limited to specific tenants cannot change or remove shared templates.' } })
    }

    try {
        # Azure Functions hands a JSON body over as a dictionary, whose keys are not properties.
        $Settings = if ($Request.Body -is [System.Collections.IDictionary]) { [pscustomobject]$Request.Body } else { $Request.Body }
        $Template = [ordered]@{}
        foreach ($Field in @('Name', 'DomainName', 'AllowedOOFType', 'AutoReplyEnabled', 'AutoForwardEnabled', 'DeliveryReportEnabled', 'NDREnabled', 'MeetingForwardNotificationEnabled', 'TNEFEnabled', 'CharacterSet', 'NonMimeCharacterSet')) {
            $Property = $Settings.PSObject.Properties[$Field]
            if ($null -eq $Property) { continue }
            $Value = $Property.Value
            if ($Value -is [System.Management.Automation.PSCustomObject] -and $null -ne $Value.PSObject.Properties['value']) { $Value = $Value.value }
            $Template[$Field] = $Value
        }
        if ([string]::IsNullOrWhiteSpace($Template.Name)) { $Template.Name = "$($Template.DomainName)" }

        $Table = Get-CippTable -tablename 'templates'
        $Table.Force = $true
        Add-CIPPAzDataTableEntity @Table -Entity @{
            JSON         = "$(ConvertTo-Json -InputObject $Template -Depth 5 -Compress)"
            RowKey       = "$GUID"
            PartitionKey = 'RemoteDomainTemplate'
        }
        $Result = "Saved remote domain template $($Template.Name)."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to save remote domain template: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
