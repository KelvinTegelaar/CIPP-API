function Invoke-ListTransportRules {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Exchange.TransportRule.Read
    .DESCRIPTION
        Lists mail flow (transport) rules configured in Exchange Online, with optional detailed view by rule ID. Supports UseReportDB=true to read the reporting database cache; AllTenants always reads the cache.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter
    $RuleId = $Request.Query.id
    # Serve from the reporting database cache instead of live Exchange. Required for AllTenants.
    $UseReportDB = $Request.Query.UseReportDB -eq $true

    try {
        if ($RuleId) {
            $Results = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-TransportRule' -cmdParams @{Identity = $RuleId }
        } elseif ($TenantFilter -eq 'AllTenants' -or $UseReportDB) {
            $ReadRules = {
                param($Tenant)
                $Rows = @(Get-CIPPDbItem -TenantFilter $Tenant -Type 'ExoTransportRules')
                if ($Rows.Count -eq 0) {
                    throw [System.Management.Automation.ItemNotFoundException]::new("No transport rules cached for $Tenant. Sync the report data first.")
                }
                foreach ($Row in $Rows) {
                    if ($Row.RowKey -eq 'ExoTransportRules-Count') { continue }
                    [CIPP.CippJson]::ConvertFromJson($Row.Data, $null)
                }
            }
            if ($Request.Query.manualPagination -eq $true) {
                # Cached rows per page, clamped between 250 and 10000. Defaults to 5000. Pages hold whole tenants.
                $PageSize = $Request.Query.PageSize -as [int]
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::OK
                        # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                        Body       = Get-CIPPReportPage -TenantFilter $TenantFilter -Type 'ExoTransportRules' -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -Report $ReadRules
                    })
            }
            $Results = if ($TenantFilter -eq 'AllTenants') {
                # -ByTenant returns an ordered domain -> rows dictionary for the caller's tenants, read one partition at a time
                $ByTenant = Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'ExoTransportRules' -ByTenant
                foreach ($Tenant in $ByTenant.Keys) {
                    foreach ($Row in $ByTenant[$Tenant]) {
                        $Rule = try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                        $Rule.PSObject.Properties.Add([psnoteproperty]::new('Tenant', $Tenant))
                        $Rule
                    }
                }
            } else {
                & $ReadRules $TenantFilter
            }
        } else {
            $Results = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-TransportRule'
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Body = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    if (!$Body) {
        $Body = [PSCustomObject]@{
            Results = @($Results)
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
