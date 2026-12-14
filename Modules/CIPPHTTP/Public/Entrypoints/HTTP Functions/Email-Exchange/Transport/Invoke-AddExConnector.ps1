function Invoke-AddExConnector {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Exchange.Connector.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers



    $Template = $Request.Body.PowerShellCommand | ConvertFrom-Json
    $ConnectorType = $Template.cippConnectorType
    $ExcludeProperties = [System.Collections.Generic.List[string]]::new()
    $ExcludeProperties.Add('GUID')
    $ExcludeProperties.Add('cippConnectorType')
    # Sender rewriting only applies to on-premises connectors.
    if ($Template.ConnectorType -ne 'OnPremises') { $ExcludeProperties.Add('SenderRewritingEnabled') }
    if ([string]::IsNullOrWhiteSpace($Template.Comment)) { $ExcludeProperties.Add('Comment') }
    $RequestParams = $Template | Select-Object -Property * -ExcludeProperty $ExcludeProperties
    $Tenants = ($Request.Body.selectedTenants).value

    $AllowedTenants = Test-CippAccess -Request $Request -TenantList

    if ('AllTenants' -notin $AllowedTenants) {
        $AllTenants = Get-Tenants -IncludeErrors
        $AllowedTenantList = $AllTenants | Where-Object { $_.customerId -in $AllowedTenants }
        $Tenants = $Tenants | Where-Object { $_ -in $AllowedTenantList.defaultDomainName }
    }

    $Failed = 0
    $Result = foreach ($TenantFilter in $Tenants) {
        try {
            # Copy per tenant so one tenant's resolved %variable% values never feed the next tenant's replacement.
            $CmdParams = $RequestParams | Select-Object -Property *
            if ($CmdParams.comment -match '%') {
                $CmdParams.comment = Get-CIPPTextReplacement -Text $CmdParams.comment -TenantFilter $TenantFilter
            }
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet "New-$($ConnectorType)connector" -cmdParams $CmdParams
            "Successfully created Connector for $TenantFilter."
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Successfully created Connector for $TenantFilter." -sev 'Info'
        } catch {
            $Failed++
            $ErrorMessage = Get-CippException -Exception $_
            "Could not create Connector for $($TenantFilter): $($ErrorMessage.NormalizedError)"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Could not create Connector for $($TenantFilter): $($ErrorMessage.NormalizedError)" -sev 'Error'
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = Get-CippBulkStatusCode -Total @($Tenants).Count -Failed $Failed
            Body       = @{Results = @($Result) }
        })

}
