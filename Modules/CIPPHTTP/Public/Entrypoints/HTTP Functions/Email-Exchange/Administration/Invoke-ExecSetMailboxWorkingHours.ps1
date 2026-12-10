function Invoke-ExecSetMailboxWorkingHours {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Exchange.Mailbox.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $Tenant = $Request.Body.tenantFilter
    $User = $Request.Body.user

    # Pickers send either the value or the whole option.
    $Days = @($Request.Body.Days | ForEach-Object { $_.value ?? $_ } | Where-Object { $_ })
    $WorkingHours = @{
        Days      = $Days
        StartTime = $Request.Body.StartTime.value ?? $Request.Body.StartTime
        EndTime   = $Request.Body.EndTime.value ?? $Request.Body.EndTime
        TimeZone  = $Request.Body.TimeZone.value ?? $Request.Body.TimeZone
    }

    try {
        if ([string]::IsNullOrWhiteSpace($User)) { throw 'A user is required.' }
        $Result = Set-CIPPMailboxWorkingHours -UserId $User -TenantFilter $Tenant @WorkingHours -APIName $APIName -Headers $Headers
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Result = "$($_.Exception.Message)"
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
