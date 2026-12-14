function Invoke-ExecCSPLicense {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Directory.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $Headers = $Request.Headers
    $APIName = $Request.Params.CIPPEndpoint ?? 'ExecCSPLicense'


    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Body.tenantFilter
    $Action = $Request.Body.Action
    $SKU = $Request.Body.SKU.value ?? $Request.Body.SKU
    $LogTarget = if ($SKU) { "SKU '$SKU'" } else { "subscription(s) '$(@($Request.Body.SubscriptionIds) -join ', ')'" }

    if ((Get-CIPPCSPProvider) -eq 'ExternalCSP') {
        try {
            switch ($Action) {
                'Add' { $null = Set-ExternalCSPSubscription -Headers $Headers -TenantFilter $TenantFilter -SKU $SKU -Add $Request.Body.Add }
                'Remove' { $null = Set-ExternalCSPSubscription -Headers $Headers -TenantFilter $TenantFilter -SKU $SKU -Remove $Request.Body.Remove }
                'NewSub' { $null = Set-ExternalCSPSubscription -Headers $Headers -TenantFilter $TenantFilter -SKU $SKU -Quantity $Request.Body.Quantity }
                'Cancel' { $null = Invoke-ExternalCSPRequest -Action Cancel -Headers $Headers -TenantFilter $TenantFilter -Body @{ subscriptionIds = @($Request.Body.SubscriptionIds) } }
                default { throw "The '$Action' action is not supported by the External CSP integration." }
            }
            $Result = 'License change executed successfully.'
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Executed External CSP license action '$Action' for $LogTarget" -Sev 'Info'
            $StatusCode = [HttpStatusCode]::OK
        } catch {
            $Result = "Failed to execute license change. Error: $_"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev 'Error' -LogData (Get-CippException -Exception $_)
            $StatusCode = [HttpStatusCode]::InternalServerError
        }
        return [HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Result
        }
    }

    try {
        if ($Action -eq 'Add') {
            $null = Set-SherwebSubscription -Headers $Headers -tenantFilter $TenantFilter -SKU $SKU -add $Request.Body.Add
        }

        if ($Action -eq 'Remove') {
            $null = Set-SherwebSubscription -Headers $Headers -tenantFilter $TenantFilter -SKU $SKU -remove $Request.Body.Remove
        }

        if ($Action -eq 'NewSub') {
            $null = Set-SherwebSubscription -Headers $Headers -tenantFilter $TenantFilter -SKU $SKU -Quantity $Request.Body.Quantity
        }
        if ($Action -eq 'Cancel') {
            $null = Remove-SherwebSubscription -Headers $Headers -tenantFilter $TenantFilter -SubscriptionIds $Request.Body.SubscriptionIds
        }

        if ($Action -eq 'ScheduleRemoval') {
            $Result = Add-SherwebScheduledLicenseRemoval -TenantFilter $TenantFilter -SKU $SKU -Remove ([int]($Request.Body.Remove ?? 1)) -DaysAfterRenewal ([int]($Request.Body.DaysAfterRenewal ?? 1)) -Headers $Headers
        } else {
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Executed Sherweb license action '$Action' for $LogTarget" -Sev 'Info'
            $Result = 'License change executed successfully.'
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Result = "Failed to execute license change. Error: $_"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev 'Error' -LogData (Get-CippException -Exception $_)
        $StatusCode = [HttpStatusCode]::InternalServerError
    }
    # If $GraphRequest is a GUID, the subscription was edited successfully, and return that it's done.
    return [HttpResponseContext]@{
        StatusCode = $StatusCode
        Body       = $Result
    }

}
