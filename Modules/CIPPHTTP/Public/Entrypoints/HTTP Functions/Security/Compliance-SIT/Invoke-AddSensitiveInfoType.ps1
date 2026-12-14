Function Invoke-AddSensitiveInfoType {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.SensitiveInfoType.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Template = $Request.Body.PowerShellCommand | ConvertFrom-Json
    $Tenants = ($Request.Body.selectedTenants).value

    # Tenant scope: a scoped role must not reach tenants outside its allowed set through selectedTenants.
    $AllowedTenants = Test-CippAccess -Request $Request -TenantList
    if ('AllTenants' -notin $AllowedTenants) {
        $AllowedTenantList = (Get-Tenants -IncludeErrors) | Where-Object { $_.customerId -in $AllowedTenants }
        $Tenants = $Tenants | Where-Object { $_ -in $AllowedTenantList.defaultDomainName }
    }

    $Failed = 0
    $Result = foreach ($TenantFilter in $Tenants) {
        $DeployResult = Set-CIPPSensitiveInfoType -TenantFilter $TenantFilter -Template $Template -APIName $APIName -Headers $Headers
        $State = if ("$DeployResult" -match '^(Created|Updated)') { 'success' } else { $Failed++; 'error' }
        [pscustomobject]@{ resultText = "$DeployResult"; state = $State }
    }

    return ([HttpResponseContext]@{
            StatusCode = Get-CippBulkStatusCode -Total @($Result).Count -Failed $Failed
            Body       = @{Results = @($Result) }
        })
}
