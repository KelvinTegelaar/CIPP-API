function Invoke-ExecClearCache {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.AppSettings.ReadWrite
    .DESCRIPTION
        Clears the caches used by CIPP and queues a refresh of all tenants. Pass TenantsOnly to clear only the tenant cache.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        Assert-CippTenantAccess -Request $Request -TenantFilter 'AllTenants'
    } catch {
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message 'Cache clear refused: the caller does not hold the permission for all tenants.' -Sev 'Warning'
        return ([HttpResponseContext]@{
                StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                Body       = @{ Results = 'Clearing the cache needs a role that holds CIPP.AppSettings.ReadWrite for all tenants.' }
            })
    }

    try {
        $Details = Remove-CIPPCache -tenantsOnly $Request.Body.TenantsOnly
        Start-CIPPOrchestrator -InputObject ([PSCustomObject]@{
                Batch            = @(@{ FunctionName = 'UpdateTenants' })
                OrchestratorName = 'UpdateTenants'
                SkipLog          = $true
            })
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message 'Cleared the cache and queued a tenant refresh.' -Sev 'Info'
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::OK
                Body       = @{
                    Results  = 'Cache has been cleared and a tenant refresh is queued.'
                    Metadata = @{ Details = $Details }
                }
            })
    } catch {
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message "Failed to clear the cache: $($_.Exception.Message)" -Sev 'Error' -LogData (Get-CippException -Exception $_)
        return ([HttpResponseContext]@{
                StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                Body       = @{ Results = "Failed to clear the cache: $($_.Exception.Message)" }
            })
    }
}
