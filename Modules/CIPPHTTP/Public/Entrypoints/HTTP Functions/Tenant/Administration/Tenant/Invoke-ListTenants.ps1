function Invoke-ListTenants {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant,TenantGroup
    .ROLE
        CIPP.Core.Read
    .DESCRIPTION
        Lists all managed tenants accessible to the current user, with support for cache clearing and tenant filtering. This is the primary endpoint for tenant enumeration. Pass Search for a fuzzy, case-insensitive substring lookup across displayName, defaultDomainName, initialDomainName and customerId when the exact domain is unknown.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers


    # Interact with query parameters or the body of the request.
    $TenantAccess = Test-CIPPAccess -Request $Request -TenantList
    Write-Information "Tenant Access: $TenantAccess"

    $AllTenantSelector = $Request.Query.AllTenantSelector -eq $true -and -not (Test-CippAllTenantsBlocked)

    # IncludeOffboardingDefaults is the pre-rename query parameter and still accepted.
    $IncludeTenantDefaults = $Request.Query.IncludeTenantDefaults ?? $Request.Query.IncludeOffboardingDefaults

    # Fuzzy tenant lookup: case-insensitive substring match over displayName, defaultDomainName,
    # initialDomainName and customerId. Arbitrary verified domains are not indexed by Get-Tenants and
    # cannot be matched here. Supports '*' wildcards. Use this when you don't know the exact domain.
    $Search = $Request.Query.Search

    if ($Request.Body.ClearCache -eq $true -or $Request.Query.TriggerRefresh) {
        if ($Headers.'X-CIPP-Origin' -eq 'mcp') {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Forbidden
                    Body       = @{ Results = 'Clearing the cache and refreshing tenants are not available through the MCP server. Use the CIPP portal instead.' }
                })
        }
        $OneTenant = -not ($Request.Body.ClearCache -eq $true) -and -not [string]::IsNullOrWhiteSpace($Request.Query.TenantFilter) -and $Request.Query.TenantFilter -ne 'AllTenants'
        try {
            Assert-CippTenantAccess -Request $Request -TenantFilter ($OneTenant ? $Request.Query.TenantFilter : 'AllTenants') -RequiredPermission 'CIPP.AppSettings.ReadWrite'
        } catch {
            return ([HttpResponseContext]@{
                    StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                    Body       = @{ Results = ($Request.Body.ClearCache -eq $true ? 'Clearing the cache needs a role that holds CIPP.AppSettings.ReadWrite for all tenants.' : $_.Exception.Message) }
                })
        }
    }

    # Clear Cache
    if ($Request.Body.ClearCache -eq $true) {
        $Results = Remove-CIPPCache -tenantsOnly $Request.Body.TenantsOnly

        $InputObject = [PSCustomObject]@{
            Batch            = @(
                @{
                    FunctionName = 'UpdateTenants'
                }
            )
            OrchestratorName = 'UpdateTenants'
            SkipLog          = $true
        }
        Start-CIPPOrchestrator -InputObject $InputObject

        $GraphRequest = [pscustomobject]@{'Results' = 'Cache has been cleared and a tenant refresh is queued.' }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::OK
                Body       = @{
                    Results  = @($GraphRequest)
                    Metadata = @{
                        Details = $Results
                    }
                }
            })
        #Get-Tenants -IncludeAll -TriggerRefresh
        return
    }
    # Re-reads the tenant given in tenantFilter, or queues a refresh of all tenants when omitted. Returns a Results message instead of the tenant list.
    if ($Request.Query.TriggerRefresh) {
        $TenantFilter = $Request.Query.TenantFilter
        if (-not [string]::IsNullOrWhiteSpace($TenantFilter) -and $TenantFilter -ne 'AllTenants') {
            $Refreshed = @(Get-Tenants -TriggerRefresh -TenantFilter $TenantFilter)
            $Results = if ($Refreshed) {
                "Refreshed tenant $($Refreshed[0].displayName) ($($Refreshed[0].defaultDomainName))."
            } else {
                "Tenant '$TenantFilter' not found."
            }
        } else {
            $InputObject = [PSCustomObject]@{
                Batch            = @(
                    @{
                        FunctionName = 'UpdateTenants'
                    }
                )
                OrchestratorName = 'UpdateTenants'
                SkipLog          = $true
            }
            Start-CIPPOrchestrator -InputObject $InputObject
            $Results = 'Refresh of all tenants queued. The list updates once it completes.'
        }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::OK
                Body       = @{ Results = $Results }
            })
    }
    try {
        $TenantFilter = $Request.Query.tenantFilter
        $tenantParams = @{
            IncludeErrors = $true
            SkipDomains   = $true
        }
        if ($TenantFilter -and $TenantFilter -ne 'AllTenants') {
            $tenantParams['TenantFilter'] = $TenantFilter
        }

        $Tenants = Get-Tenants @tenantParams

        if ($TenantAccess -notcontains 'AllTenants') {
            $Tenants = $Tenants | Where-Object -Property customerId -In $TenantAccess
        }

        if ($Search) {
            $Tenants = @($Tenants | Where-Object {
                    $_.displayName -like "*$Search*" -or
                    $_.defaultDomainName -like "*$Search*" -or
                    $_.initialDomainName -like "*$Search*" -or
                    $_.customerId -like "*$Search*"
                })
        }

        # If offboarding defaults are requested, fetch them
        if ($IncludeTenantDefaults -eq 'true' -and $Tenants) {
            $PropertiesTable = Get-CippTable -TableName 'TenantProperties'

            # Get all offboarding defaults for all tenants in one query for performance
            $AllDefaultRows = Get-CIPPAzDataTableEntity @PropertiesTable -Filter "RowKey eq 'OffboardingDefaults' or RowKey eq 'VacationDefaults'"
            $AllOffboardingDefaults = $AllDefaultRows | Where-Object { $_.RowKey -eq 'OffboardingDefaults' }
            $AllVacationDefaults = $AllDefaultRows | Where-Object { $_.RowKey -eq 'VacationDefaults' }

            # Add offboarding defaults to each tenant
            foreach ($Tenant in $Tenants) {
                $TenantDefaults = $AllOffboardingDefaults | Where-Object { $_.PartitionKey -eq $Tenant.customerId } | Select-Object -First 1
                if (-not $TenantDefaults) {
                    $TenantDefaults = $AllOffboardingDefaults | Where-Object { $_.PartitionKey -eq $Tenant.initialDomainName } | Select-Object -First 1
                }
                if ($TenantDefaults) {
                    try {
                        $Tenant | Add-Member -MemberType NoteProperty -Name 'offboardingDefaults' -Value ($TenantDefaults.Value | ConvertFrom-Json) -Force
                    } catch {
                        Write-LogMessage -headers $Headers -API $APIName -message "Failed to parse offboarding defaults for tenant $($Tenant.defaultDomainName): $($_.Exception.Message)" -sev 'Warning'
                        $Tenant | Add-Member -MemberType NoteProperty -Name 'offboardingDefaults' -Value $null -Force
                    }
                } else {
                    $Tenant | Add-Member -MemberType NoteProperty -Name 'offboardingDefaults' -Value $null -Force
                }

                $TenantVacation = $AllVacationDefaults | Where-Object { $_.PartitionKey -eq $Tenant.customerId } | Select-Object -First 1
                if (-not $TenantVacation) {
                    $TenantVacation = $AllVacationDefaults | Where-Object { $_.PartitionKey -eq $Tenant.initialDomainName } | Select-Object -First 1
                }
                $ParsedVacation = $null
                if ($TenantVacation) {
                    try {
                        $ParsedVacation = $TenantVacation.Value | ConvertFrom-Json
                    } catch {
                        Write-LogMessage -headers $Headers -API $APIName -message "Failed to parse vacation defaults for tenant $($Tenant.defaultDomainName): $($_.Exception.Message)" -sev 'Warning'
                    }
                }
                $Tenant | Add-Member -MemberType NoteProperty -Name 'vacationDefaults' -Value $ParsedVacation -Force
            }
        }

        if (($null -eq $TenantFilter -or $TenantFilter -eq 'null') -or $Request.Query.Mode -eq 'TenantList') {
            $TenantList = [system.collections.generic.list[object]]::new()
            if ($AllTenantSelector -eq $true) {
                $AllTenantsObject = @{
                    customerId        = 'AllTenants'
                    defaultDomainName = 'AllTenants'
                    displayName       = '*All Tenants'
                    domains           = 'AllTenants'
                }

                # Add offboarding defaults to AllTenants object if requested
                if ($IncludeTenantDefaults -eq 'true') {
                    $AllTenantsObject.offboardingDefaults = $null
                    $AllTenantsObject.vacationDefaults = $null
                }

                $TenantList.Add($AllTenantsObject) | Out-Null

                if (($Tenants).length -gt 1) {
                    $TenantList.AddRange($Tenants) | Out-Null
                } elseif ($Tenants) {
                    $TenantList.Add($Tenants) | Out-Null
                }
                $body = $TenantList
            } else {
                $Body = $Tenants
            }
            if ($Request.Query.Mode -eq 'TenantList') {
                # Get-TenantGroups is cached and already scoped to the groups the caller may see.
                $GroupsByCustomerId = @{}
                try {
                    foreach ($Group in @(Get-TenantGroups)) {
                        foreach ($Member in @($Group.Members)) {
                            if (!$Member.customerId) { continue }
                            if (-not $GroupsByCustomerId.ContainsKey($Member.customerId)) {
                                $GroupsByCustomerId[$Member.customerId] = [System.Collections.Generic.List[object]]::new()
                            }
                            $GroupsByCustomerId[$Member.customerId].Add([PSCustomObject]@{
                                    Name      = $Group.Name
                                    GroupType = $Group.GroupType
                                })
                        }
                    }
                } catch {
                    Write-LogMessage -headers $Headers -API $APIName -message "Failed to retrieve tenant groups for the tenant list. The error is: $($_.Exception.Message)" -Sev 'Warning'
                }

                # add portal link properties. The unary comma on tenantGroups is required:
                # Select-Object unrolls calculated property values.
                $Body = $Body | Select-Object *, @{Name = 'tenantGroups'; Expression = { , @($GroupsByCustomerId[$_.customerId] | Sort-Object -Property Name) } },
                @{Name = 'portal_m365'; Expression = { "https://admin.cloud.microsoft/?delegatedOrg=$($_.initialDomainName)" } },
                @{Name = 'portal_exchange'; Expression = { "https://admin.cloud.microsoft/exchange?delegatedOrg=$($_.initialDomainName)" } },
                @{Name = 'portal_entra'; Expression = { "https://entra.microsoft.com/$($_.defaultDomainName)" } },
                @{Name = 'portal_teams'; Expression = { "https://admin.teams.microsoft.com?delegatedOrg=$($_.initialDomainName)" } },
                @{Name = 'portal_azure'; Expression = { "https://portal.azure.com/$($_.defaultDomainName)" } },
                @{Name = 'portal_intune'; Expression = { "https://intune.microsoft.com/$($_.defaultDomainName)" } },
                @{Name = 'portal_security'; Expression = { "https://security.microsoft.com/?tid=$($_.customerId)" } },
                @{Name = 'portal_compliance'; Expression = { "https://purview.microsoft.com/?tid=$($_.customerId)" } },
                @{Name = 'portal_sharepoint'; Expression = {
                        # Unlike the other portals, SharePoint's host name cannot be derived from the
                        # tenant - it has to be resolved through Graph. Hand out the cached URL when we
                        # have one so the link behaves like every other portal, and fall back to the
                        # endpoint that resolves (and caches) it on first use.
                        #
                        # A cached URL whose TLD does not match the tenant's own was stored before
                        # sovereign clouds were handled (a .com link for a sharepoint.de tenant,
                        # issue #269). Send those back through the resolver, which overwrites the row.
                        $CachedAdminUrl = $_.SharepointAdminUrl
                        if ($CachedAdminUrl -and $_.initialDomainName) {
                            $ExpectedTld = (Get-CIPPSharePointDomain -TenantDomain $_.initialDomainName) -split '\.' | Select-Object -Last 1
                            if ((([uri]$CachedAdminUrl).Host -split '\.' | Select-Object -Last 1) -ne $ExpectedTld) { $CachedAdminUrl = $null }
                        }
                        if ($CachedAdminUrl) { $CachedAdminUrl } else { "/api/ListSharePointAdminUrl?tenantFilter=$($_.defaultDomainName)" }
                    }
                },
                @{Name = 'portal_platform'; Expression = { "https://admin.powerplatform.microsoft.com/account/login/$($_.customerId)" } },
                @{Name = 'portal_bi'; Expression = { "https://app.powerbi.com/admin-portal?ctid=$($_.customerId)" } }
            }

        } else {
            $body = $Tenants
        }

        Write-LogMessage -headers $Headers -tenant $TenantFilter -API $APIName -message 'Listed Tenant Details' -Sev 'Debug'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        Write-LogMessage -headers $Headers -tenant $TenantFilter -API $APIName -message "List Tenant failed. The error is: $($_.Exception.Message)" -Sev 'Error'
        $body = [pscustomobject]@{
            'Results'         = "Failed to retrieve tenants: $($_.Exception.Message)"
            defaultDomainName = ''
            displayName       = 'Failed to retrieve tenants. Perform a permission check.'
            customerId        = ''

        }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($Body)
        })


}
