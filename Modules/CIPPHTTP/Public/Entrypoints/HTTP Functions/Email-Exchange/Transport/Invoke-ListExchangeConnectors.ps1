function Invoke-ListExchangeConnectors {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Exchange.Connector.Read
    .DESCRIPTION
        Lists inbound and outbound mail flow connectors configured in Exchange Online. Supports UseReportDB=true to read the reporting database cache; AllTenants always reads the cache.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter
    # Serve from the reporting database cache instead of live Exchange. Required for AllTenants.
    $UseReportDB = $Request.Query.UseReportDB -eq $true

    try {
        if ($TenantFilter -eq 'AllTenants' -or $UseReportDB) {
            $ReadConnectors = {
                param($Tenant)
                $Collected = 0
                foreach ($Type in 'ExoOutboundConnector', 'ExoInboundConnector') {
                    $Direction = if ($Type -eq 'ExoOutboundConnector') { 'outbound' } else { 'Inbound' }
                    foreach ($Row in Get-CIPPDbItem -TenantFilter $Tenant -Type $Type) {
                        # The count row alone means this direction was collected and has no connectors
                        if ($Row.RowKey -eq "$Type-Count") { $Collected++; continue }
                        $Connector = [CIPP.CippJson]::ConvertFromJson($Row.Data, $null)
                        $Connector.PSObject.Properties.Add([psnoteproperty]::new('cippconnectortype', $Direction))
                        $Connector
                    }
                }
                # One direction alone would show a tenant as having no connectors of the other kind
                if ($Collected -lt 2) {
                    throw [System.Management.Automation.ItemNotFoundException]::new("Connectors are not fully cached for $Tenant. Sync the report data first.")
                }
            }
            if ($Request.Query.manualPagination -eq $true) {
                # Cached rows per page, clamped between 250 and 10000. Defaults to 5000. Pages hold whole tenants.
                $PageSize = $Request.Query.PageSize -as [int]
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::OK
                        # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                        Body       = Get-CIPPReportPage -TenantFilter $TenantFilter -Type 'ExoOutboundConnector', 'ExoInboundConnector' -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -Report $ReadConnectors
                    })
            }
            $Results = if ($TenantFilter -eq 'AllTenants') {
                foreach ($Type in 'ExoOutboundConnector', 'ExoInboundConnector') {
                    $Direction = if ($Type -eq 'ExoOutboundConnector') { 'outbound' } else { 'Inbound' }
                    # -ByTenant returns an ordered domain -> rows dictionary for the caller's tenants, read one partition at a time
                    $ByTenant = Get-CIPPDbItem -TenantFilter $TenantFilter -Type $Type -ByTenant
                    foreach ($Tenant in $ByTenant.PSBase.Keys) {
                        foreach ($Row in $ByTenant[$Tenant]) {
                            $Connector = try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                            $Connector.PSObject.Properties.Add([psnoteproperty]::new('cippconnectortype', $Direction))
                            $Connector.PSObject.Properties.Add([psnoteproperty]::new('Tenant', $Tenant))
                            $Connector
                        }
                    }
                }
            } else {
                & $ReadConnectors $TenantFilter
            }
        } else {
            $Results = @(
                New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-OutboundConnector' | Select-Object *, @{n = 'cippconnectortype'; e = { 'outbound' } }
                New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-InboundConnector' | Select-Object *, @{n = 'cippconnectortype'; e = { 'Inbound' } }
            )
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
