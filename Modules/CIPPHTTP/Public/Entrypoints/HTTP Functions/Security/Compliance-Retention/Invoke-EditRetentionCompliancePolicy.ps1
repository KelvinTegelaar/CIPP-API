Function Invoke-EditRetentionCompliancePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.RetentionCompliancePolicy.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    $Identity = $Request.Query.Identity ?? $Request.Body.Identity ?? $Request.Body.Name
    $State = $Request.Query.State ?? $Request.Body.State
    # The policy's Type from the list. AppRetention is a Teams, Viva Engage or Copilot (app retention) policy.
    $Type = $Request.Query.Type ?? $Request.Body.Type

    # Refused: Preservation Lock can never be removed and is applied only from Deploy Retention Policy.
    if ($null -ne $Request.Body.parameters.RestrictiveRetention) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'Preservation Lock cannot be changed here. To apply it, deploy the policy from Deploy Retention Policy with Apply Preservation Lock (permanent) turned on.' }
            })
    }

    try {
        $Params = @{
            Identity = $Identity
        }

        if ($State) {
            $Params['Enabled'] = ($State -eq 'enable' -or $State -eq $true -or $State -eq 'true')
        }

        if ($Request.Body.parameters) {
            $Request.Body.parameters.PSObject.Properties | ForEach-Object {
                if ($_.Name -ne 'Identity') { $Params[$_.Name] = $_.Value }
            }
        }

        $Cmdlet = if ($Type -eq 'AppRetention') { 'Set-AppRetentionCompliancePolicy' } else { 'Set-RetentionCompliancePolicy' }
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet $Cmdlet -cmdParams $Params -Compliance -AsApp -useSystemMailbox $true -ErrorAction Stop
        $Result = "Updated Retention compliance policy $Identity"
        Write-LogMessage -Headers $Request.Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed updating Retention compliance policy $Identity. Error: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Request.Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Error -LogData $ErrorMessage
        $StatusCode = if ($_.Exception.Message -match 'ManagementObjectNotFoundException|ErrorPolicyNotFoundException') { [HttpStatusCode]::NotFound } else { [HttpStatusCode]::InternalServerError }
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{Results = $Result }
        })

}
