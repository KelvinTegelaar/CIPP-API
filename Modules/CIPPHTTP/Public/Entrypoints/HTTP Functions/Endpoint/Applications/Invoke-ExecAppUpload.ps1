function Invoke-ExecAppUpload {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Endpoint.Application.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Headers = $Request.Headers
    $APIName = $Request.Params.CIPPEndpoint ?? 'ExecAppUpload'

    try {
        # Start the orchestrator directly - it handles queuing internally
        Start-ApplicationOrchestrator -AllowCollision
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message 'Application upload job started' -Sev 'Info'
        $Results = [pscustomobject]@{'Results' = 'Application upload job has started. Track the logbook for results.' }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message "Failed to start application upload. Error: $($_.Exception.Message)" -Sev 'Error' -LogData $ErrorMessage
        $Results = [pscustomobject]@{'Results' = "Failed to start application upload. Error: $($_.Exception.Message)" }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Results
        })

}
