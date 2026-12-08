
function Invoke-ListGraphRequest {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        CIPP.Core.Read
    .DESCRIPTION
        Proxies an arbitrary Microsoft Graph API GET request for a tenant. Supports custom endpoints, filters, pagination, and field selection via query parameters. If a request returns a permission error, retry with AsApp set to true: admin and application-scoped endpoints (for example admin/sharepoint/settings) require the application's own permissions rather than the default delegated access.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    Write-LogMessage -headers $Headers -API $APIName -message 'Accessed this API' -Sev 'Debug'

    $CippLink = ([System.Uri]$TriggerMetadata.Headers.Referer).PathAndQuery
    # Craft breaks egress accounting out per Graph resource on this header.
    $EgressHeaders = @{ 'X-Craft-Endpoint' = (Get-CippGraphEndpointLabel -Endpoint $Request.Query.Endpoint) }

    $Parameters = @{}
    if ($Request.Query.'$filter') {
        $Parameters.'$filter' = $Request.Query.'$filter'
    }

    if (!$Request.Query.'$filter' -and $Request.Query.graphFilter) {
        $Parameters.'$filter' = $Request.Query.graphFilter
    }

    if ($Request.Query.'$select') {
        $Parameters.'$select' = $Request.Query.'$select'
    }

    if ($Request.Query.'$expand') {
        $Parameters.'$expand' = $Request.Query.'$expand'
    }

    if ($Request.Query.expand) {
        $Parameters.'expand' = $Request.Query.expand
    }

    # Graph's page size, NOT a result limit. This endpoint follows @odata.nextLink to the
    # end by default, so $top alone changes how many round trips it makes and not how many
    # records come back - asking for 1 still returns everything. Pair it with NoPagination
    # to stop after one page, or manualPagination to page through deliberately.
    if ($Request.Query.'$top') {
        $Parameters.'$top' = $Request.Query.'$top'
    }

    if ($Request.Query.'$count') {
        $Parameters.'$count' = ([string]([System.Convert]::ToBoolean($Request.Query.'$count'))).ToLower()
    }


    if ($Request.Query.'$orderby') {
        $Parameters.'$orderby' = $Request.Query.'$orderby'
    }

    if ($Request.Query.'$search') {
        $Parameters.'$search' = $Request.Query.'$search'
    }

    if ($Request.Query.'$format') {
        $Parameters.'$format' = $Request.Query.'$format'
    }

    $GraphRequestParams = @{
        # The Graph path to call, without the version prefix - 'users',
        # 'deviceManagement/managedDevices', 'groups/<id>/members'. Use ListGraphSchema to
        # check what an endpoint returns before spending a call on it.
        Endpoint   = $Request.Query.Endpoint
        Parameters = $Parameters
        CippLink   = $CippLink
    }

    if ($Request.Query.TenantFilter) {
        $GraphRequestParams.TenantFilter = $Request.Query.TenantFilter
    } elseif (@(Test-CIPPAccess -Request $Request -TenantList) -notcontains 'AllTenants') {
        # No tenant means the partner tenant, and this proxy returns partner-level results unfiltered.
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::Forbidden
                Body       = @{ Results = 'Select a tenant: your role is limited to specific tenants, so this request cannot run against the partner tenant.' }
            })
    }

    if ($Request.Query.QueueId) {
        $GraphRequestParams.QueueId = $Request.Query.QueueId
    }

    # Graph API version to call: v1.0 or beta. Defaults to beta when omitted.
    switch ($Request.Query.Version) {
        'v1.0' { $GraphRequestParams.Version = 'v1.0' }
        'beta' { $GraphRequestParams.Version = 'beta' }
        default {
            if ($Request.Query.Version) {
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::BadRequest
                        Body       = 'Version must be v1.0 or beta.'
                    })
            }
        }
    }

    # Return only the first page and stop. The default follows every @odata.nextLink until
    # the collection is exhausted, which on a large tenant is both slow and very large - use
    # this with $top when a sample is enough.
    if ($Request.Query.NoPagination) {
        $GraphRequestParams.NoPagination = [System.Convert]::ToBoolean($Request.Query.NoPagination)
    }

    # Return one page plus its @odata.nextLink in the response metadata, so the caller can
    # fetch the next page itself by passing that link back as nextLink. Use this to walk a
    # large collection in bounded steps rather than pulling it all at once.
    if ($Request.Query.manualPagination) {
        $GraphRequestParams.ManualPagination = [System.Convert]::ToBoolean($Request.Query.manualPagination)
    }

    # $top is Graph's page size, so $top=1 with pagination fetches the entire collection one
    # record per round trip. A caller asking for 1 wants one record; only an explicit
    # NoPagination/manualPagination overrides this.
    if ($Parameters.'$top' -eq '1' -and $null -eq $Request.Query.NoPagination -and $null -eq $Request.Query.manualPagination) {
        $GraphRequestParams.NoPagination = $true
    }

    # Continue a manualPagination walk: pass back the @odata.nextLink returned with the
    # previous page. Endpoint is still required, and the other query options are already
    # encoded in the link.
    if ($Request.Query.nextLink) {
        $GraphRequestParams.nextLink = $Request.Query.nextLink
    }

    # Paged AllTenants cache reads only: target page size in bytes of raw JSON, clamped
    # between 262144 and 8388608 (default 4000000). Pages always hold at least one whole tenant.
    if ($Request.Query.maxPageBytes -as [int]) {
        $GraphRequestParams.MaxPageBytes = [int]$Request.Query.maxPageBytes
    }

    # Return just the number of matching records instead of the records themselves. The
    # cheapest way to size a collection before deciding whether to fetch it.
    if ($Request.Query.CountOnly) {
        $GraphRequestParams.CountOnly = [System.Convert]::ToBoolean($Request.Query.CountOnly)
    }

    if ($Request.Query.QueueNameOverride) {
        $GraphRequestParams.QueueNameOverride = [string]$Request.Query.QueueNameOverride
    }

    if ($Request.Query.ReverseTenantLookup) {
        $GraphRequestParams.ReverseTenantLookup = [System.Convert]::ToBoolean($Request.Query.ReverseTenantLookup)
    }

    if ($Request.Query.ReverseTenantLookupProperty) {
        $GraphRequestParams.ReverseTenantLookupProperty = $Request.Query.ReverseTenantLookupProperty
    }

    if ($Request.Query.SkipCache) {
        $GraphRequestParams.SkipCache = [System.Convert]::ToBoolean($Request.Query.SkipCache)
    }

    if ($Request.Query.ListProperties) {
        $GraphRequestParams.NoPagination = $true
        $GraphRequestParams.Parameters.'$select' = ''
        if ($Request.Query.TenantFilter -eq 'AllTenants') {
            $GraphRequestParams.TenantFilter = (Get-Tenants | Select-Object -First 1).customerId
        }
    }

    if ($Request.Query.AsApp) {
        $GraphRequestParams.AsApp = [System.Convert]::ToBoolean($Request.Query.AsApp)
    }

    # AllTenants only: queue just the tenants missing from a partial cache, serving the cached rows meanwhile.
    if ($Request.Query.FillMissing) {
        $GraphRequestParams.FillMissing = [System.Convert]::ToBoolean($Request.Query.FillMissing)
    }

    # AllTenants only: query every tenant again although a cache exists, serving the cached rows until each is replaced.
    if ($Request.Query.RefreshCache) {
        $GraphRequestParams.RefreshCache = [System.Convert]::ToBoolean($Request.Query.RefreshCache)
    }

    $CacheStatus = @{}
    if ($Request.Query.TenantFilter -eq 'AllTenants') {
        $GraphRequestParams.CacheStatus = $CacheStatus
    }

    $Metadata = $GraphRequestParams

    # Use raw JSON passthrough for AllTenants cached results when no post-processing is needed.
    $UseRawJson = $Request.Query.TenantFilter -eq 'AllTenants' -and
                  -not $Request.Query.ListProperties -and
                  -not $Request.Query.Sort

    try {
        if ($UseRawJson) {
            $GraphRequestParams.RawJsonArray = $true
        }
        $Results = Get-GraphRequestList @GraphRequestParams
        # How many tenants the cached rows cover, and the run filling in the rest
        $Metadata.Remove('CacheStatus')
        if ($CacheStatus.ExpectedTenants) {
            $Metadata.CachedTenants = $CacheStatus.CachedTenants
            $Metadata.ExpectedTenants = $CacheStatus.ExpectedTenants
            if ($CacheStatus.QueueId) { $Metadata.QueueId = $CacheStatus.QueueId }
        }

        if ($script:LastGraphResponseHeaders) {
            $Metadata.GraphHeaders = $script:LastGraphResponseHeaders
        }

        # Paged AllTenants cache serve: one page of tenant blobs plus Metadata.nextLink.
        if ($UseRawJson -and $Results -isnot [string] -and $Results.PSObject.Properties.Name -contains 'CippPagedJson') {
            if ($Request.Headers.'x-ms-coldstart' -eq 1) {
                $Metadata.ColdStart = $true
            }
            if ($Results.CippNextLink) {
                $Metadata.nextLink = $Results.CippNextLink
            } else {
                # Do not echo the incoming token back on the final page.
                $Metadata.Remove('nextLink')
            }
            $MetadataJson = ConvertTo-Json -InputObject $Metadata -Depth 5 -Compress
            $GraphRequestData = '{"Results":' + $Results.CippPagedJson + ',"Metadata":' + $MetadataJson + '}'

            return ([HttpResponseContext]@{
                    StatusCode  = [HttpStatusCode]::OK
                    ContentType = 'application/json'
                    Headers     = $EgressHeaders
                    Body        = $GraphRequestData
                })
        }

        # RawJsonArray returns a JSON string directly — skip object-level processing
        if ($UseRawJson -and $Results -is [string] -and $Results.StartsWith('[')) {
            if ($Request.Headers.'x-ms-coldstart' -eq 1) {
                $Metadata.ColdStart = $true
            }
            $MetadataJson = ConvertTo-Json -InputObject $Metadata -Depth 5 -Compress
            $GraphRequestData = '{"Results":' + $Results + ',"Metadata":' + $MetadataJson + '}'
            $StatusCode = [HttpStatusCode]::OK

            return ([HttpResponseContext]@{
                    StatusCode  = $StatusCode
                    ContentType = 'application/json'
                    Headers     = $EgressHeaders
                    Body        = $GraphRequestData
                })
        }

        # The paging marker is a row with a nextLink property: last on a single-tenant page, one per tenant in cached
        # AllTenants rows. An indexed property lookup, unlike enumerating every row's properties, costs next to nothing.
        $HasMarker = $false
        foreach ($Row in $Results) {
            if ($null -ne $Row -and $null -ne $Row.PSObject.Properties['nextLink']) { $HasMarker = $true; break }
        }
        if ($HasMarker) {
            $NextLink = $null
            $Results = foreach ($Row in $Results) {
                if ($null -ne $Row -and $null -ne $Row.PSObject.Properties['nextLink']) {
                    if ($Row.nextLink) { $NextLink = $Row.nextLink }
                    continue
                }
                $Row
            }
            if ($NextLink -and $Request.Query.TenantFilter -ne 'AllTenants') {
                Write-Information "NextLink: $NextLink"
                $Metadata['nextLink'] = $NextLink
            } else {
                $Metadata.Remove('nextLink')
            }
        } else {
            $Metadata.Remove('nextLink')
        }
        if ($Request.Query.ListProperties) {
            $Columns = ($Results | Select-Object -First 1).PSObject.Properties.Name
            $Results = $Columns | Where-Object { @('Tenant', 'CippStatus') -notcontains $_ }
        } else {
            if ($Results.Queued -eq $true) {
                $Metadata.Queued = $Results.Queued
                $Metadata.QueueMessage = $Results.QueueMessage
                $Metadata.QueueId = $Results.QueueId
                $Results = @()
            }
        }

        if ($Request.Headers.'x-ms-coldstart' -eq 1) {
            $Metadata.ColdStart = $true
        }

        $GraphRequestData = [PSCustomObject]@{
            Results  = @($Results)
            Metadata = $Metadata
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $GraphRequestData = "Graph Error: $(Get-NormalizedError $_.Exception.Message) - Endpoint: $($Request.Query.Endpoint)"
        if ($Request.Query.IgnoreErrors) { $StatusCode = [HttpStatusCode]::OK }
        else { $StatusCode = [HttpStatusCode]::BadRequest }
    }

    if ($request.Query.Sort) {
        $GraphRequestData.Results = $GraphRequestData.Results | Sort-Object -Property $request.Query.Sort
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Headers    = $EgressHeaders
            Body       = $GraphRequestData
        })
}
