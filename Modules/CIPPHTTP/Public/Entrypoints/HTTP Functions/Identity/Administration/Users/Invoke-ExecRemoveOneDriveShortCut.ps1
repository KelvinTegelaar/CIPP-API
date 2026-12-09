Function Invoke-ExecRemoveOneDriveShortCut {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Identity.User.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $Headers = $Request.Headers

    $TenantFilter = $Request.Body.tenantFilter
    $Username = $Request.Body.username
    if ($Username -is [psobject] -and $Username.value) { $Username = $Username.value }
    $ItemId = $Request.Body.id
    if ($ItemId -is [psobject] -and $ItemId.value) { $ItemId = $ItemId.value }
    $Name = $Request.Body.name
    if ($Name -is [psobject] -and $Name.value) { $Name = $Name.value }

    try {
        if ([string]::IsNullOrWhiteSpace($Username) -or [string]::IsNullOrWhiteSpace($ItemId)) {
            throw 'username and id are required to remove an OneDrive shortcut'
        }
        if ([string]$ItemId -notmatch '^[A-Za-z0-9!_-]+\z') {
            throw [System.ArgumentException]::new("'$ItemId' is not a valid OneDrive item id.")
        }
        $EscapedUser = [System.Uri]::EscapeDataString($Username)
        $Listed = $null
        foreach ($Folder in 'root', 'special/shortcuts') {
            foreach ($Child in New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$EscapedUser/drive/$Folder/children?`$select=id,remoteItem" -tenantid $TenantFilter -asapp $true -extraHeaders @{ Prefer = 'Include-Feature=AddToOneDrive' }) {
                if ($Child.id -eq $ItemId) {
                    $Listed = $Child
                    break
                }
            }
            if ($Listed) { break }
        }
        if (-not $Listed.remoteItem) {
            throw [System.ArgumentException]::new("Item $ItemId is not a OneDrive shortcut.")
        }
        $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/users/$EscapedUser/drive/items/$($Listed.id)" -tenantid $TenantFilter -type 'DELETE' -asapp $true
        $Label = if ($Name) { "'$Name'" } else { $ItemId }
        $Result = "Removed OneDrive shortcut $Label for $Username"
        Write-LogMessage -API 'Remove OneDrive shortcut' -tenant $TenantFilter -headers $Headers -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Could not remove OneDrive shortcut for $Username : $($ErrorMessage.NormalizedError)"
        Write-LogMessage -API 'Remove OneDrive shortcut' -tenant $TenantFilter -headers $Headers -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{'Results' = $Result }
        })
}
