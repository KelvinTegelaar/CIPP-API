function Invoke-ListCrossTenantAccessDetails {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Administration.Read
    .DESCRIPTION
        Reads a single tenant's default or partner cross-tenant access policy and its explicitly configured Microsoft 365 capabilities. Omit partnerTenantId for the default policy.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = "$($Request.Query.tenantFilter)".Trim()
    $PartnerTenantId = "$($Request.Query.partnerTenantId)".Trim()
    $ParsedId = [guid]::Empty
    if (-not $TenantFilter -or $TenantFilter -eq 'AllTenants') {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'Select a single tenant to view its cross-tenant access settings.' }
            })
    }
    if ($PartnerTenantId -and -not [guid]::TryParse($PartnerTenantId, [ref]$ParsedId)) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'partnerTenantId must be a tenant ID.' }
            })
    }

    $BaseUri = 'https://graph.microsoft.com/v1.0/policies/crossTenantAccessPolicy'
    $PolicyUri = if ($PartnerTenantId) { "$BaseUri/partners/$PartnerTenantId" } else { "$BaseUri/default" }
    try {
        $Policy = New-GraphGetRequest -uri $PolicyUri -tenantid $TenantFilter -AsApp $true
        $Capabilities = @(New-GraphGetRequest -uri "$PolicyUri/m365Capabilities" -tenantid $TenantFilter)
        $Body = @([PSCustomObject]@{ policy = $Policy; capabilities = $Capabilities })
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Body = @{ Results = "Could not load cross-tenant access settings: $(Get-NormalizedError -Message $_.Exception.Message)" }
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
