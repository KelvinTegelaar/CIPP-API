function Invoke-ListUserOneDriveUsage {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Sharepoint.Site.Read
    .DESCRIPTION
        Returns the storage used, the storage quota and the web address of one user's OneDrive. Answers 404 when the user has no OneDrive.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Query.tenantFilter
    # The user's object ID or user principal name.
    $UserId = $Request.Query.userId

    if (-not $UserId) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'userId is required' }
            })
    }

    try {
        $EscapedUser = [System.Uri]::EscapeDataString($UserId)
        $Drive = New-GraphGetRequest -uri "https://graph.microsoft.com/v1.0/users/$EscapedUser/drive?`$select=quota,webUrl" -tenantid $TenantFilter -asapp $true
        $StatusCode = [HttpStatusCode]::OK
        $Body = @([PSCustomObject]@{
                storageUsedInBytes      = $Drive.quota.used
                storageAllocatedInBytes = $Drive.quota.total
                webUrl                  = $Drive.webUrl
            })
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Could not get OneDrive usage: $ErrorMessage" }
        # Graph errors arrive as text only, so a OneDrive that was never set up is recognised by its message
        if ($StatusCode -eq [HttpStatusCode]::InternalServerError -and $ErrorMessage -match 'itemNotFound|ResourceNotFound|mysite not found|resource could not be found|does not have a drive') {
            $StatusCode = [HttpStatusCode]::NotFound
            $Body = @{ Results = 'This user does not have a OneDrive.' }
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
