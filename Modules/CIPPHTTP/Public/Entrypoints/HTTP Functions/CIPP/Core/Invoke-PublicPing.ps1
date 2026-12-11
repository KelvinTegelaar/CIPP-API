function Invoke-PublicPing {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Public
    #>
    [CmdletBinding()]
    Param(
        $Request,
        $TriggerMetadata
    )

    $Body = @{
        Results = @{
            Message   = 'Pong'
            Timestamp = (Get-Date).ToUniversalTime()
            RequestId = $TriggerMetadata.InvocationId
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = ($Body | ConvertTo-Json -Depth 5)
        })
}
