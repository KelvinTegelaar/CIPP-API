Function Invoke-EditDlpCompliancePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.DlpCompliancePolicy.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    $Identity = $Request.Query.Identity ?? $Request.Body.Identity ?? $Request.Body.Name
    $State = $Request.Query.State ?? $Request.Body.State
    $Mode = $Request.Query.Mode ?? $Request.Body.Mode
    if (-not $Mode -and $State) {
        $Mode = if ($State -eq 'enable' -or $State -eq $true -or $State -eq 'true') { 'Enable' } else { 'Disable' }
    }

    if ($Mode -and $Mode -notin @('Enable', 'Disable', 'TestWithNotifications', 'TestWithoutNotifications')) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = "Invalid mode '$Mode'. Use Enable, Disable, TestWithNotifications or TestWithoutNotifications." }
            })
    }

    try {
        $Params = @{
            Identity = $Identity
        }

        if ($Mode) {
            $Params['Mode'] = $Mode
        }

        # Allow passing arbitrary additional params via Body.parameters
        if ($Request.Body.parameters) {
            $Request.Body.parameters.PSObject.Properties | ForEach-Object {
                if ($_.Name -ne 'Identity') { $Params[$_.Name] = $_.Value }
            }
        }

        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-DlpCompliancePolicy' -cmdParams $Params -Compliance -useSystemMailbox $true
        $Result = "Updated DLP compliance policy $Identity"
        Write-LogMessage -Headers $Request.Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed updating DLP compliance policy $Identity. Error: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Request.Headers -API $APIName -tenant $TenantFilter -message $Result -Sev Error -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{Results = $Result }
        })

}
