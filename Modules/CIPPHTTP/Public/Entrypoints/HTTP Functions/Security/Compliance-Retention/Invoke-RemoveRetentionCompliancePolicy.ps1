Function Invoke-RemoveRetentionCompliancePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.RetentionCompliancePolicy.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    $Identity = $Request.Query.Identity ?? $Request.Body.Identity ?? $Request.Body.Name
    $ForceRemoval = $Request.Body.ForceDeletion -eq $true
    # The policy's Type from the list. AppRetention is a Teams, Viva Engage or Copilot (app retention) policy.
    $Type = $Request.Query.Type ?? $Request.Body.Type

    try {
        $Params = @{
            Identity = $Identity
        }
        if ($ForceRemoval) { $Params['ForceDeletion'] = $true }

        $Cmdlet = if ($Type -eq 'AppRetention') { 'Remove-AppRetentionCompliancePolicy' } else { 'Remove-RetentionCompliancePolicy' }
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet $Cmdlet -cmdParams $Params -Compliance -AsApp -useSystemMailbox $true -ErrorAction Stop
        $Result = "Deleted Retention compliance policy $Identity"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to delete Retention compliance policy $Identity - $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Error -LogData $ErrorMessage
        $StatusCode = if ($_.Exception.Message -match 'ManagementObjectNotFoundException|ErrorPolicyNotFoundException') { [HttpStatusCode]::NotFound } else { [HttpStatusCode]::InternalServerError }
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{Results = $Result }
        })

}
