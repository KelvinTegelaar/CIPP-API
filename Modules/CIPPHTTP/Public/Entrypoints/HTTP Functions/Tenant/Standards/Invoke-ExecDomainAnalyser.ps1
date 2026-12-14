function Invoke-ExecDomainAnalyser {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.DomainAnalyser.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    # Call the wrapper - it handles queuing internally via Start-CIPPOrchestrator
    $Params = @{
        SkipExchangeFilter = $true
    }
    if ($Request.Body.tenantFilter) {
        $Params.TenantFilter = $Request.Body.tenantFilter.value ?? $Request.Body.tenantFilter
    }

    # AnyTenant: the orchestrator runs outside this request's scope, so restricted callers
    # need a single in-scope tenant; Get-Tenants is narrowed to the caller's allowed tenants
    $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
    if ($AllowedTenants -notcontains 'AllTenants') {
        if (-not $Params.TenantFilter -or $Params.TenantFilter -eq 'AllTenants' -or -not (Get-Tenants -TenantFilter $Params.TenantFilter)) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Forbidden
                    Body       = [pscustomobject]@{'Results' = 'Access to this tenant is not allowed' }
                })
        }
    }

    $LogTenant = if ($Params.TenantFilter) { $Params.TenantFilter } else { 'Global' }
    $Run = Start-DomainOrchestrator @Params
    $StatusCode = [HttpStatusCode]::OK
    if ($Run.Skipped) {
        $Message = 'A Domain Analyser run is already running, so this request was skipped'
        Write-LogMessage -headers $Request.Headers -API 'DomainAnalyser' -tenant $LogTenant -message $Message -sev Info
    } elseif ($Run.QueueId) {
        $Message = 'Domain Analyser started'
        Write-LogMessage -headers $Request.Headers -API 'DomainAnalyser' -tenant $LogTenant -message $Message -sev Info
    } else {
        $Message = 'Domain Analyser error: check logs'
        $StatusCode = [HttpStatusCode]::InternalServerError
        Write-LogMessage -headers $Request.Headers -API 'DomainAnalyser' -tenant $LogTenant -message 'Domain Analyser could not be started' -sev Error
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = [pscustomobject]@{ Results = $Message; QueueId = $Run.QueueId }
        })
}
