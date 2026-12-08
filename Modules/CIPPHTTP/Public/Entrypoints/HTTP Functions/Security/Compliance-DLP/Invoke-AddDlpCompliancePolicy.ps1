Function Invoke-AddDlpCompliancePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.DlpCompliancePolicy.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Template = try { $Request.Body.PowerShellCommand | ConvertFrom-Json -ErrorAction Stop } catch { $null }
    if ($Template -isnot [System.Management.Automation.PSCustomObject] -or [string]::IsNullOrWhiteSpace($Template.Name)) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'PowerShellCommand must be the DLP policy as JSON, with a Name.' }
            })
    }
    $Template.PSObject.Properties.Remove('CompleteSnapshot')
    $Tenants = ($Request.Body.selectedTenants).value

    # Tenant scope: a scoped role must not reach tenants outside its allowed set through selectedTenants.
    $AllowedTenants = Test-CippAccess -Request $Request -TenantList
    if ('AllTenants' -notin $AllowedTenants) {
        $AllowedTenantList = (Get-Tenants -IncludeErrors) | Where-Object { $_.customerId -in $AllowedTenants }
        $Tenants = $Tenants | Where-Object { $_ -in $AllowedTenantList.defaultDomainName }
    }

    $Failed = 0
    $Result = foreach ($TenantFilter in $Tenants) {
        $DeployResult = Set-CIPPDlpCompliancePolicy -TenantFilter $TenantFilter -Template $Template -APIName $APIName -Headers $Headers
        $State = if ("$DeployResult" -match '^(Could not deploy|Failed)') { $Failed++; 'error' } else { 'success' }
        [pscustomobject]@{ resultText = "$DeployResult"; state = $State }
    }

    return ([HttpResponseContext]@{
            StatusCode = Get-CippBulkStatusCode -Total @($Result).Count -Failed $Failed
            Body       = @{Results = @($Result) }
        })
}
