function Invoke-ListRemoteDomains {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Exchange.RemoteDomain.Read
    .DESCRIPTION
        Lists the remote domains configured in Exchange Online, which control automatic replies, automatic forwarding and message format per recipient domain. Supports UseReportDB=true to read the reporting database cache; AllTenants always reads the cache.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter
    # Serve from the reporting database cache instead of live Exchange. Required for AllTenants.
    $UseReportDB = $Request.Query.UseReportDB -eq $true

    try {
        if ($TenantFilter -eq 'AllTenants' -or $UseReportDB) {
            if ($Request.Query.manualPagination -eq $true) {
                # Cached rows per page, clamped between 250 and 10000. Defaults to 5000. Pages hold whole tenants.
                $PageSize = $Request.Query.PageSize -as [int]
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::OK
                        # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                        Body       = Get-CIPPReportPage -TenantFilter $TenantFilter -Type 'ExoRemoteDomain' -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -Report {
                            param($Tenant)
                            $Rows = @(Get-CIPPDbItem -TenantFilter $Tenant -Type 'ExoRemoteDomain')
                            if ($Rows.Count -eq 0) {
                                throw [System.Management.Automation.ItemNotFoundException]::new("No remote domains cached for $Tenant. Sync the report data first.")
                            }
                            foreach ($Row in $Rows) {
                                if ($Row.RowKey -eq 'ExoRemoteDomain-Count') { continue }
                                [CIPP.CippJson]::ConvertFromJson($Row.Data, $null)
                            }
                        }
                    })
            }
            # -ByTenant returns an ordered domain -> rows dictionary for the caller's tenants, read one partition at a time
            $ByTenant = Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'ExoRemoteDomain' -ByTenant
            if ($TenantFilter -ne 'AllTenants' -and $ByTenant.PSBase.Count -eq 0) {
                throw [System.Management.Automation.ItemNotFoundException]::new("No remote domains cached for $TenantFilter. Sync the report data first.")
            }
            $Results = foreach ($Tenant in $ByTenant.PSBase.Keys) {
                foreach ($Row in $ByTenant[$Tenant]) {
                    $Domain = try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                    $Domain.PSObject.Properties.Add([psnoteproperty]::new('Tenant', $Tenant))
                    $Domain
                }
            }
        } else {
            $Results = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RemoteDomain'
        }
        $Body = @($Results)
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Body = @{ Results = Get-NormalizedError -Message $_.Exception.Message }
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
