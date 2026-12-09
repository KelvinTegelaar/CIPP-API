function Invoke-ExecTenantRefresh {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.AppSettings.ReadWrite
    .DESCRIPTION
        Re-reads the tenant given in tenantFilter, or queues a refresh of all tenants when it is omitted.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Default domain name or tenant ID. Leave empty to refresh all tenants.
    $TenantFilter = $Request.Body.tenantFilter
    if ([string]::IsNullOrWhiteSpace($TenantFilter)) { $TenantFilter = 'AllTenants' }

    try {
        Assert-CippTenantAccess -Request $Request -TenantFilter $TenantFilter
    } catch {
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Tenant refresh refused: $($_.Exception.Message)" -Sev 'Warning'
        return ([HttpResponseContext]@{
                StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                Body       = @{ Results = $_.Exception.Message }
            })
    }

    try {
        if ($TenantFilter -ne 'AllTenants') {
            $Refreshed = @(Get-Tenants -TriggerRefresh -TenantFilter $TenantFilter)
            if (-not $Refreshed) {
                throw [System.Management.Automation.ItemNotFoundException]::new("Tenant '$TenantFilter' not found.")
            }
            $Results = "Refreshed tenant $($Refreshed[0].displayName) ($($Refreshed[0].defaultDomainName))."
        } else {
            Start-CIPPOrchestrator -InputObject ([PSCustomObject]@{
                    Batch            = @(@{ FunctionName = 'UpdateTenants' })
                    OrchestratorName = 'UpdateTenants'
                    SkipLog          = $true
                })
            $Results = 'Refresh of all tenants queued. The list updates once it completes.'
        }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Results -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Results = $_.Exception.Message
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Tenant refresh failed: $Results" -Sev ($StatusCode -eq [HttpStatusCode]::InternalServerError ? 'Error' : 'Warning') -LogData (Get-CippException -Exception $_)
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Results }
        })
}
