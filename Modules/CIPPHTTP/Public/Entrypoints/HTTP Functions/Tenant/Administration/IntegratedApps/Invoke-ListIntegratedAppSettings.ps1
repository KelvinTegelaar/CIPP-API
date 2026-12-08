function Invoke-ListIntegratedAppSettings {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.IntegratedApps.Read
    .SYNOPSIS
        Get Integrated apps org settings
    .DESCRIPTION
        Returns the tenant's org-wide Integrated apps settings: whether users may install Microsoft apps, third-party
        apps (and only Microsoft certified ones) and custom apps built by the organization.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Query.tenantFilter
    if (-not $TenantFilter) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'tenantFilter is required' } })
    }

    try {
        $Settings = (New-GraphGetRequest -uri 'https://admin.microsoft.com/fd/addins/api/v2/settings?keys=AreFirstPartyAppsAllowed,AreThirdPartyAppsAllowed,AreMicrosoftCertified3PAppsAllowed,AreLOBAppsAllowed' -tenantid $TenantFilter -scope 'https://admin.microsoft.com/.default' -NoPagination $true).settings
        # Microsoft hides Outlook add-ins uploaded in the admin center from partner (GDAP) sign-ins and refuses to deploy
        # or change them (AoboUserDetected); direct tenants and the partner tenant sign in as their own users.
        $Tenant = @(Get-Tenants -TenantFilter $TenantFilter)[0]
        $Body = [PSCustomObject]@{
            areFirstPartyAppsAllowed           = $Settings.areFirstPartyAppsAllowed
            areThirdPartyAppsAllowed           = $Settings.areThirdPartyAppsAllowed
            areMicrosoftCertified3PAppsAllowed = $Settings.areMicrosoftCertified3PAppsAllowed
            areLOBAppsAllowed                  = $Settings.areLOBAppsAllowed
            partnerConnection                  = "$($Tenant.delegatedPrivilegeStatus)" -ne 'directTenant' -and "$($Tenant.customerId)" -ne $env:TenantID
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Body = @{ Results = "Failed to read integrated apps settings: $($ErrorMessage.NormalizedError)" }
        Write-LogMessage -headers $Request.Headers -API $Request.Params.CIPPEndpoint -tenant $TenantFilter -message $Body.Results -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
