Function Invoke-RemoveAPDevice {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Endpoint.Autopilot.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter ?? $Request.body.tenantFilter
    $Deviceid = $Request.Query.ID ?? $Request.body.ID

    if (-not $TenantFilter -or $TenantFilter -eq 'null') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'tenantFilter is required' } })
    }

    try {
        $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/deviceManagement/windowsAutopilotDeviceIdentities/$Deviceid" -tenantid $TenantFilter -type DELETE
        $Result = "Deleted autopilot device $Deviceid"
        Write-LogMessage -headers $Request.Headers -tenant $TenantFilter -API $APIName -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
        # Force a sync, this can give "too many requests" if deleting a bunch of devices though.
        try {
            $null = New-GraphPOSTRequest -uri 'https://graph.microsoft.com/beta/deviceManagement/windowsAutopilotSettings/sync' -tenantid $TenantFilter -type POST -body '{}'
        } catch {
            $SyncError = Get-CippException -Exception $_
            $Result = "$Result. Microsoft did not accept the Autopilot sync, so the device may stay in the list until the next sync."
            Write-LogMessage -headers $Request.Headers -tenant $TenantFilter -API $APIName -message "Autopilot sync after deleting device $Deviceid was not accepted: $($SyncError.NormalizedError)" -Sev 'Warning' -LogData $SyncError
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to delete device $($Deviceid): $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Request.Headers -tenant $TenantFilter -API $APIName -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    $Body = [pscustomobject]@{'Results' = "$Result" }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })

}
