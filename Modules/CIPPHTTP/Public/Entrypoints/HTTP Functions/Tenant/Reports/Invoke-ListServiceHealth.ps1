Function Invoke-ListServiceHealth {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Tenant.Administration.Read
    .DESCRIPTION
        Lists active Microsoft 365 service health issues and advisories for a tenant or all tenants.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter

    if ($TenantFilter -eq 'AllTenants') {
        $Tenants = @(Get-Tenants)
        # ponytail: first page only; active issues per tenant fit in one. Follow @odata.nextLink if that ever stops holding.
        $TenantRequests = foreach ($Tenant in $Tenants) {
            @{ TenantFilter = $Tenant.defaultDomainName; Requests = @(@{ id = '1'; method = 'GET'; url = 'admin/serviceAnnouncement/issues?$filter=endDateTime%20eq%20null' }) }
        }
        $Sent = @(if ($Tenants.Count) { New-GraphMultiTenantBulkRequest -TenantRequests @($TenantRequests) -AsApp $false })
        $ResultHealthSummary = for ($i = 0; $i -lt $Tenants.Count; $i++) {
            $Response = $Sent[$i].Responses[0]
            if ($Sent[$i].Error -or $Response.status -ge 300) {
                Write-Information "Service Health failed for $($Tenants[$i].defaultDomainName): $($Sent[$i].Error ?? $Response.body.error.message)"
                continue
            }
            foreach ($Issue in $Response.body.value) {
                $Issue.PSObject.Properties.Add([psnoteproperty]::new('tenant', $Tenants[$i].displayName))
                $Issue.PSObject.Properties.Add([psnoteproperty]::new('defaultDomainName', $Tenants[$i].defaultDomainName))
                $Issue
            }
        }
    } else {
        $TenantName = $Request.Query.displayName
        $DefaultDomainName = $Request.Query.defaultDomainName
        $ResultHealthSummary = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/admin/serviceAnnouncement/issues?`$filter=endDateTime eq null" -tenantid $TenantFilter
        $ResultHealthSummary | Add-Member -NotePropertyName 'tenant' -NotePropertyValue $TenantName
        $ResultHealthSummary | Add-Member -NotePropertyName 'defaultDomainName' -NotePropertyValue $DefaultDomainName
        Write-Information "Processed Service Health for $TenantName"
    }
    $Results = foreach ($h in $ResultHealthSummary) {
        [PSCustomObject]@{
            TenantName        = $h.tenant
            DefaultDomainName = $h.defaultDomainName
            issueId           = $h.ID
            service           = $h.service
            type              = $h.feature
            desc              = $h.impactDescription
        }
    }

    $StatusCode = [HttpStatusCode]::OK

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($Results)
        })

}
