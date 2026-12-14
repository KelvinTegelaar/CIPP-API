function Invoke-AddRemoteDomain {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Exchange.RemoteDomain.ReadWrite
    .DESCRIPTION
        Creates a remote domain in each selected tenant, or updates the remote domain that already covers the same domain name. A DomainName of * updates the Default remote domain. Settings left out of the body are not changed.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Domain the settings apply to, such as contoso.com or *.contoso.com. * is the Default remote domain.
    if ([string]::IsNullOrWhiteSpace($Request.Body.DomainName)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'DomainName is required' } })
    }

    # Tenants to write to; a single tenantFilter is used when this is left out.
    $Tenants = @(@($Request.Body.selectedTenants.value ?? $Request.Body.tenantFilter).Where({ -not [string]::IsNullOrWhiteSpace($_) }))
    if ($Tenants.Count -eq 0 -or 'AllTenants' -in $Tenants) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Select one or more tenants. All Tenants is not supported here.' } })
    }

    $AllowedDomains = $null
    $AllowedTenants = Test-CippAccess -Request $Request -TenantList
    if ('AllTenants' -notin $AllowedTenants) {
        $AllowedDomains = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Tenant in Get-Tenants -IncludeErrors) {
            if ($Tenant.customerId -in $AllowedTenants) { [void]$AllowedDomains.Add($Tenant.defaultDomainName) }
        }
        if (@($Tenants.Where({ $AllowedDomains.Contains("$_") })).Count -eq 0) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = 'You do not have access to any of the selected tenants.' } })
        }
    }

    $Failed = 0
    $Results = foreach ($TenantFilter in $Tenants) {
        if ($null -ne $AllowedDomains -and -not $AllowedDomains.Contains("$TenantFilter")) {
            $Failed++
            @{ resultText = "$($TenantFilter): You do not have access to this tenant."; state = 'error' }
            continue
        }
        try {
            $Message = Set-CIPPRemoteDomain -TenantFilter $TenantFilter -Settings $Request.Body -APIName $APIName -Headers $Headers
            @{ resultText = "$($TenantFilter): $Message"; state = 'success' }
        } catch {
            $Failed++
            $ErrorMessage = Get-CippException -Exception $_
            $Message = "$($TenantFilter): Could not save remote domain $($Request.Body.DomainName). $($ErrorMessage.NormalizedError)"
            $Severity = if ($_.Exception -is [System.ArgumentException]) { 'Warning' } else { 'Error' }
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev $Severity -LogData $ErrorMessage
            @{ resultText = $Message; state = 'error' }
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = Get-CippBulkStatusCode -Total $Tenants.Count -Failed $Failed
            Body       = @{ Results = @($Results) }
        })
}
