using namespace System.Net
using namespace Microsoft.Azure.Functions.PowerShellWorker
function New-CippCoreRequest {
    <#
    .SYNOPSIS
        Main entrypoint for all HTTP triggered functions in CIPP, this must live in the CIPPCore module
    .DESCRIPTION
        This function is the main entry point for all HTTP triggered functions in CIPP. It routes requests to the appropriate function based on the CIPPEndpoint parameter in the request.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($Request, $TriggerMetadata)

    # Initialize per-request timing
    $HttpTimings = @{}
    $HttpTotalStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    # Initialize and reset the per-invocation context slots. This has to happen before anything
    # reads them: workers are reused between requests, so whatever the previous invocation left
    # behind is still in scope until it is explicitly cleared.
    Initialize-CippRequestContext

    # Set InvocationId in AsyncLocal storage for console logging correlation
    if ($global:TelemetryClient -and $TriggerMetadata.InvocationId) {
        $script:CippInvocationIdStorage.Value = $TriggerMetadata.InvocationId
    }

    $FunctionName = 'Invoke-{0}' -f $Request.Params.CIPPEndpoint
    Write-Debug "API Endpoint: $($Request.Params.CIPPEndpoint) | Frontend Version: $($Request.Headers.'X-CIPP-Version' ?? 'Not specified')"

    # Store action source + acting identity for outbound User-Agent attribution
    Set-CippUserAgentContext -Headers $Request.Headers

    # Check if endpoint is disabled via feature flags
    $FeatureFlags = Get-CIPPFeatureFlag

    # In CIPP-NG, force-enable SuperAdminNG regardless of the stored flag state.
    if ($env:CIPPNG -eq 'true') {
        foreach ($Flag in $FeatureFlags) {
            if ($Flag.Id -eq 'SuperAdminNG') {
                $Flag.Enabled = $true
            }
        }
    }

    $DisabledEndpoint = foreach ($Flag in @($FeatureFlags)) { if ($Flag.Enabled -eq $false -and $Flag.Endpoints -contains $Request.Params.CIPPEndpoint) { $Flag; break } }

    if ($DisabledEndpoint) {
        Write-Information "Endpoint $($Request.Params.CIPPEndpoint) is disabled via feature flag: $($DisabledEndpoint.Name)"
        $HttpTotalStopwatch.Stop()
        if ($Request.Params.CIPPEndpoint -eq 'ExecMcp') {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::ServiceUnavailable
                    Headers    = @{ 'Content-Type' = 'application/json' }
                    Body       = (@{ jsonrpc = '2.0'; id = $null; error = @{ code = -32001; message = 'The MCP Server feature is disabled on this CIPP instance. Enable it in CIPP > Application Settings > Features.' } } | ConvertTo-Json -Compress)
                })
        }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::ServiceUnavailable
                Body       = "This feature has been disabled: $($DisabledEndpoint.Description)"
            })
    }

    # Block all API calls except /api/me when subscription has ended
    if ([System.Environment]::GetEnvironmentVariable('cipp_hosted_subscription_ended') -and $Request.Params.CIPPEndpoint -ne 'me') {
        $HttpTotalStopwatch.Stop()
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::Forbidden
                Body       = 'Your CIPP subscription has ended. Access to this instance is no longer available.'
            })
    }

    # The stored frontend version is kept in the process environment, shared by every worker, so a client on that version costs no table read
    if ($Request.Headers.'X-CIPP-Version' -and $Request.Headers.'X-CIPP-Version' -ne [System.Environment]::GetEnvironmentVariable('CIPP_FRONTEND_VERSION')) {
        $Table = Get-CippTable -tablename 'Version'
        $FrontendVer = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'Version' and RowKey eq 'frontend'"

        if (!$FrontendVer -or ([semver]$FrontendVer.Version -lt [semver]$Request.Headers.'X-CIPP-Version')) {
            Add-CIPPAzDataTableEntity @Table -Entity ([pscustomobject]@{
                    PartitionKey = 'Version'
                    RowKey       = 'frontend'
                    Version      = $Request.Headers.'X-CIPP-Version'
                }) -Force
            [System.Environment]::SetEnvironmentVariable('CIPP_FRONTEND_VERSION', [string]$Request.Headers.'X-CIPP-Version')
        } else {
            [System.Environment]::SetEnvironmentVariable('CIPP_FRONTEND_VERSION', [string]$FrontendVer.Version)
            if ([semver]$FrontendVer.Version -gt [semver]$Request.Headers.'X-CIPP-Version') {
                Write-Warning "Client version $($Request.Headers.'X-CIPP-Version') is older than the current frontend version $($FrontendVer.Version)"
            }
        }
    }

    # A request names a tenant (tenantFilter) or a tenant group (tenantGroup), in the query or the body, never both. A group
    # runs the endpoint's All Tenants path with the request scope narrowed to the group, so endpoints see
    # tenantFilter=AllTenants and tenantGroup in the query, on a copy.
    $BodyTenantFilter = foreach ($Value in @($Request.Body.tenantFilter)) { if ($Value) { $Value; break } }
    $BodyTenantFilter = [string]($BodyTenantFilter.value ?? $BodyTenantFilter)
    if ([string]$Request.Query.tenantFilter -like 'group:*' -or $BodyTenantFilter -like 'group:*') {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = 'Send a tenant group as tenantGroup, not tenantFilter.'
            })
    }
    $TenantGroup = $Request.Query.tenantGroup ?? $(foreach ($Value in @($Request.Body.tenantGroup)) { if ($Value) { $Value; break } })
    if ($TenantGroup) {
        if (@($FeatureFlags).Where({ $_.Id -eq 'TenantGroupSelector' -and -not $_.Enabled }).Count) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::BadRequest
                    Body       = 'Tenant group selection is turned off. Enable it in Application Settings > Features.'
                })
        }
        if ($Request.Query.tenantFilter -or $BodyTenantFilter) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::BadRequest
                    Body       = 'Send tenantFilter or tenantGroup, not both.'
                })
        }
        $Query = @{}
        if ($Request.Query -is [System.Collections.IDictionary]) {
            foreach ($Key in $Request.Query.Keys) { $Query[$Key] = $Request.Query[$Key] }
        } else {
            foreach ($Property in $Request.Query.PSObject.Properties) { $Query[$Property.Name] = $Property.Value }
        }
        $Query.tenantFilter = 'AllTenants'
        $Query.tenantGroup = $TenantGroup
        $Request.Query = $Query
    }

    $HttpTrigger = @{
        Request         = [pscustomobject]($Request)
        TriggerMetadata = $TriggerMetadata
    }

    if ($PSCmdlet.ShouldProcess("Processing request for $($Request.Params.CIPPEndpoint)")) {
        # Set script scope variables for Graph API to indicate HTTP request/high priority
        $script:XMsThrottlePriority = 'high'

        # Invoke-Me is not a function: looking it up misses and searches every module on disk
        if ($FunctionName -eq 'Invoke-Me' -or $ExecutionContext.InvokeCommand.GetCommand($FunctionName, 'Function')) {
            try {
                $swAccess = [System.Diagnostics.Stopwatch]::StartNew()
                $Access = Test-CIPPAccess -Request $Request
                $swAccess.Stop()
                $HttpTimings['AccessCheck'] = $swAccess.Elapsed.TotalMilliseconds
                if ($FunctionName -eq 'Invoke-Me') {
                    $HttpTotalStopwatch.Stop()
                    $HttpTimings['Total'] = $HttpTotalStopwatch.Elapsed.TotalMilliseconds
                    if ($DebugPreference -ne 'SilentlyContinue') {
                        $HttpTimingsRounded = [ordered]@{}
                        foreach ($Key in ($HttpTimings.Keys | Sort-Object)) { $HttpTimingsRounded[$Key] = [math]::Round($HttpTimings[$Key], 2) }
                        Write-Debug "#### HTTP Request Timings #### $($HttpTimingsRounded | ConvertTo-Json -Compress)"
                    }
                    return $Access
                }
                # One access line per real endpoint call; /me returns above and the
                # scope lookups below stay silent. Context is set by Test-CIPPAccess.
                if ($script:CippAccessUserContext) {
                    Write-Information "Access: $($script:CippAccessUserContext.User) [$($script:CippAccessUserContext.Roles -join ', ')] -> $($Request.Params.CIPPEndpoint)"
                }
                $script:CippRealtimeUser = $Request.Headers.'x-ms-client-principal-name'
            } catch {
                $DeniedUser = if ($script:CippAccessUserContext) { " for user $($script:CippAccessUserContext.User) [$($script:CippAccessUserContext.Roles -join ', ')]" } else { '' }
                Write-Information "Access denied for $FunctionName$($DeniedUser) : $($_.Exception.Message)"
                $HttpTotalStopwatch.Stop()
                $HttpTimings['Total'] = $HttpTotalStopwatch.Elapsed.TotalMilliseconds
                if ($DebugPreference -ne 'SilentlyContinue') {
                    $HttpTimingsRounded = [ordered]@{}
                    foreach ($Key in ($HttpTimings.Keys | Sort-Object)) { $HttpTimingsRounded[$Key] = [math]::Round($HttpTimings[$Key], 2) }
                    Write-Debug "#### HTTP Request Timings #### $($HttpTimingsRounded | ConvertTo-Json -Compress)"
                }
                return ([HttpResponseContext]@{
                        StatusCode = if ($_.Exception -is [System.ArgumentException]) { [HttpStatusCode]::BadRequest } else { [HttpStatusCode]::Forbidden }
                        Body       = $_.Exception.Message
                    })
            }
            $swTenants = [System.Diagnostics.Stopwatch]::StartNew()
            # The @() wrap is load-bearing: a scope-only call can return an empty list (a
            # restricted caller entitled to nothing), and a bare assignment unwraps that to
            # $null - the sentinel consumers read as 'unrestricted'. The wrap keeps the empty
            # list an empty list so the storage below stores a restricted scope, not a free pass.
            $AllowedTenants = @(Test-CippAccess -Request $Request -TenantList)
            $swTenants.Stop()
            $HttpTimings['AllowedTenants'] = $swTenants.Elapsed.TotalMilliseconds

            $swGroups = [System.Diagnostics.Stopwatch]::StartNew()
            $AllowedGroups = @(Test-CippAccess -Request $Request -GroupList)
            $swGroups.Stop()
            $HttpTimings['AllowedGroups'] = $swGroups.Elapsed.TotalMilliseconds

            # Assign on every path, including the unrestricted one. Only writing the slot when
            # access is limited is what allowed a restricted user's scope to survive into the
            # next request handled by the same worker, silently filtering results for someone
            # entitled to see everything.
            if ($AllowedTenants -notcontains 'AllTenants') {
                Write-Warning 'Limiting tenant access'
                $script:CippAllowedTenantsStorage.Value = $AllowedTenants
            } else {
                $script:CippAllowedTenantsStorage.Value = $null
            }
            if ($AllowedGroups -notcontains 'AllGroups') {
                Write-Warning 'Limiting group access'
                $script:CippAllowedGroupsStorage.Value = $AllowedGroups
            } else {
                $script:CippAllowedGroupsStorage.Value = $null
            }
            # Groups this caller may see but not target; Get-TenantGroups shows only their reachable members
            $script:CippGroupsVisibleByTenantStorage.Value = $AllowedGroups -notcontains 'AllGroups' -and (Test-CippAccess -Request $Request -GroupsByTenant) -eq $true

            $ErrorMark = if ($global:Error.Count) { $global:Error[0] }
            $HttpResponse = $null
            try {
                Write-Debug "Access: $Access"
                Write-LogMessage -headers $Request.Headers -API $Request.Params.CIPPEndpoint -message 'Accessed this API' -Sev 'Debug'
                if ($Access) {
                    # Prepare telemetry metadata for HTTP API call
                    $metadata = @{
                        Endpoint     = $Request.Params.CIPPEndpoint
                        FunctionName = $FunctionName
                        Method       = $Request.Method
                        TriggerType  = 'HTTP'
                    }

                    # Add tenant filter if present
                    if ($Request.Query.TenantFilter) {
                        $metadata['Tenant'] = $Request.Query.TenantFilter
                    } elseif ($Request.Body.TenantFilter) {
                        $metadata['Tenant'] = $Request.Body.TenantFilter
                    }

                    # Add user info if available
                    if ($Request.Headers.'x-ms-client-principal-name') {
                        $metadata['User'] = $Request.Headers.'x-ms-client-principal-name'
                    }

                    # Wrap the API call execution with telemetry
                    $swInvoke = [System.Diagnostics.Stopwatch]::StartNew()
                    $Response = Measure-CippTask -TaskName $Request.Params.CIPPEndpoint -Metadata $metadata -Script { & $FunctionName @HttpTrigger }
                    $swInvoke.Stop()
                    $HttpTimings['InvokeEndpoint'] = $swInvoke.Elapsed.TotalMilliseconds

                    # Filter to only return HttpResponseContext objects
                    $HttpResponse = foreach ($Item in @($Response)) { if ($Item.PSObject.TypeNames -eq 'Microsoft.Azure.Functions.PowerShellWorker.HttpResponseContext') { $Item; break } }
                    if (-not $HttpResponse) {
                        # If no valid response context found, create a default success response
                        $HttpResponse = if ($Response.PSObject.Properties.Name -contains 'StatusCode' -and $Response.PSObject.Properties.Name -contains 'Body') {
                            @{ StatusCode = $Response.StatusCode; Body = $Response.Body }
                        } else {
                            @{ StatusCode = [HttpStatusCode]::OK; Body = $Response }
                        }
                    }
                    $HttpResponse = [HttpResponseContext]$HttpResponse
                }
            } catch {
                Write-Warning "Exception occurred on HTTP trigger ($FunctionName): $($_.Exception.Message)"
                $HttpResponse = [HttpResponseContext]@{
                    StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                    Body       = $_.Exception.Message
                }
            }

            # Endpoints catch their own errors, so look for an out-of-memory error raised anywhere during this request (a module's own $Error stays empty)
            if ($HttpResponse -and [int]$HttpResponse.StatusCode -ge 500 -and $global:Error.Where({ [object]::ReferenceEquals($_, $ErrorMark) }, 'Until').Where({ ($_.Exception ?? $_).ToString() -match '(^|---> )System\.OutOfMemoryException' }, 'First').Count -gt 0) {
                Write-Warning "Out of memory on HTTP trigger ($FunctionName)"
                $HttpResponse = [HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::InternalServerError
                    Body       = @{
                        Results = if ($Request.Query.manualPagination -eq $true) {
                            'This page is too large for the server to build. Request a smaller page (PageSize), or narrow tenantFilter to a single tenant.'
                        } elseif ((Get-Command -Name $FunctionName).Definition -match 'manualPagination') {
                            'This result is too large for the server to return in one response. Request it in pages with manualPagination=true and follow Metadata.nextLink, or narrow tenantFilter to a single tenant.'
                        } else {
                            'This result is too large for the server to return in one response. Narrow tenantFilter to a single tenant.'
                        }
                    }
                }
            }

            $HttpTotalStopwatch.Stop()
            $HttpTimings['Total'] = $HttpTotalStopwatch.Elapsed.TotalMilliseconds
            if ($DebugPreference -ne 'SilentlyContinue') {
                $HttpTimingsRounded = [ordered]@{}
                foreach ($Key in ($HttpTimings.Keys | Sort-Object)) { $HttpTimingsRounded[$Key] = [math]::Round($HttpTimings[$Key], 2) }
                Write-Debug "#### HTTP Request Timings #### $($HttpTimingsRounded | ConvertTo-Json -Compress)"
            }
            return $HttpResponse
        } else {
            $HttpTotalStopwatch.Stop()
            $HttpTimings['Total'] = $HttpTotalStopwatch.Elapsed.TotalMilliseconds
            if ($DebugPreference -ne 'SilentlyContinue') {
                $HttpTimingsRounded = [ordered]@{}
                foreach ($Key in ($HttpTimings.Keys | Sort-Object)) { $HttpTimingsRounded[$Key] = [math]::Round($HttpTimings[$Key], 2) }
                Write-Debug "#### HTTP Request Timings #### $($HttpTimingsRounded | ConvertTo-Json -Compress)"
            }
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::NotFound
                    Body       = 'Endpoint not found'
                })
        }
    } else {
        $HttpTotalStopwatch.Stop()
        $HttpTimings['Total'] = $HttpTotalStopwatch.Elapsed.TotalMilliseconds
        if ($DebugPreference -ne 'SilentlyContinue') {
            $HttpTimingsRounded = [ordered]@{}
            foreach ($Key in ($HttpTimings.Keys | Sort-Object)) { $HttpTimingsRounded[$Key] = [math]::Round($HttpTimings[$Key], 2) }
            Write-Debug "#### HTTP Request Timings #### $($HttpTimingsRounded | ConvertTo-Json -Compress)"
        }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::PreconditionFailed
                Body       = 'Request not processed'
            })
    }
}
