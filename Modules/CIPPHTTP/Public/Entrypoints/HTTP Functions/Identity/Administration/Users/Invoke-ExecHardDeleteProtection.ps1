function Invoke-ExecHardDeleteProtection {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Directory.ReadWrite
    .DESCRIPTION
        Enables Microsoft Entra hard deletion protection (preview) on a user, group, application or service principal. The protection cannot be removed once enabled.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $ValidTypes = @('users', 'groups', 'applications', 'servicePrincipals')

    $TenantFilter = $Request.Body.tenantFilter
    $Type = $Request.Body.Type
    $ID = $Request.Body.ID
    $DisplayName = $Request.Body.displayName ?? $ID

    # Type and ID go into the Graph URL.
    if ($ValidTypes -cnotcontains $Type -or -not (Test-IsGuid -String "$ID")) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ 'Results' = "Type must be one of $($ValidTypes -join ', ') and ID must be an object id." }
            })
    }

    try {
        # CIPP-SAM holds HardDeletionSetting.ReadWrite.Enable as an application permission only.
        $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$Type/$ID" -tenantid $TenantFilter -type PATCH -body '{"isHardDeleteProtectionEnabled":true}' -AsApp $true
        $Result = "Enabled hard deletion protection for $DisplayName."
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to enable hard deletion protection for $DisplayName. $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ 'Results' = $Result }
        })
}
