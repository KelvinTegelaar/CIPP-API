function Update-CIPPDynamicTenantGroups {
    <#
    .SYNOPSIS
        Update dynamic tenant groups based on their rules
    .DESCRIPTION
        This function processes dynamic tenant group rules and updates membership accordingly
    .PARAMETER GroupId
        The group IDs to update. If not provided, all dynamic groups will be updated
    .PARAMETER TenantFilter
        The customerId of the only tenant to evaluate. Other tenants keep their membership
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [string[]]$GroupId,
        [string]$TenantFilter
    )

    try {
        $GroupTable = Get-CippTable -tablename 'TenantGroups'
        $MembersTable = Get-CippTable -tablename 'TenantGroupMembers'
        $LicenseCacheTable = Get-CippTable -tablename 'cachetenantskus'

        $SkuHashtable = $null

        $DynamicGroups = Get-CIPPAzDataTableEntity @GroupTable -Filter "PartitionKey eq 'TenantGroup' and GroupType eq 'dynamic'"
        if ($GroupId) {
            $DynamicGroups = @($DynamicGroups).Where({ $_.RowKey -in $GroupId })
        }

        if (-not $DynamicGroups) {
            Write-LogMessage -API 'TenantGroups' -message 'No dynamic groups found to process' -sev Info
            return @{ MembersAdded = 0; MembersRemoved = 0; GroupsProcessed = 0 }
        }

        $AllTenants = Get-Tenants -IncludeErrors
        if ($TenantFilter) {
            $AllTenants = @($AllTenants).Where({ $_.customerId -eq $TenantFilter })
            if (-not $AllTenants) {
                # Evaluating nobody would read as 'no longer matches' and remove the tenant
                Write-LogMessage -API 'TenantGroups' -message "Tenant $TenantFilter was not found, dynamic groups left unchanged" -sev Warning
                return @{ MembersAdded = 0; MembersRemoved = 0; GroupsProcessed = 0 }
            }
        }
        $TotalMembersAdded = 0
        $TotalMembersRemoved = 0
        $GroupsProcessed = 0
        $GdapAgeByCustomer = $null
        $GdapFetchAttempted = $false
        $MailProviderByCustomer = $null

        # Pre-load tenant group memberships for tenantGroupMember rules
        # This creates a cache to avoid repeated table queries during rule evaluation
        $script:TenantGroupMembersCache = @{}
        $AllGroupMembers = Get-CIPPAzDataTableEntity @MembersTable -Filter "PartitionKey eq 'Member'"
        foreach ($Member in $AllGroupMembers) {
            if (-not $Member.GroupId) {
                continue
            }
            if (-not $script:TenantGroupMembersCache.ContainsKey($Member.GroupId)) {
                $script:TenantGroupMembersCache[$Member.GroupId] = [system.collections.generic.list[string]]::new()
            }
            $script:TenantGroupMembersCache[$Member.GroupId].Add($Member.customerId)
        }

        foreach ($Group in $DynamicGroups) {
            try {
                Write-LogMessage -API 'TenantGroups' -message "Processing dynamic group: $($Group.Name)" -sev Info
                $Rules = @($Group.DynamicRules | ConvertFrom-Json)
                if (!$Rules -or $Rules.Count -eq 0) {
                    throw 'No rules found for dynamic group.'
                }

                $RequiresLicense = $Rules.property -contains 'availableLicense'
                $RequiresCustomVariables = $Rules.property -contains 'customVariable'
                $RequiresServicePlans = $Rules.property -contains 'availableServicePlan'
                $RequiresGdapAge = $Rules.property -contains 'gdapRelationshipAge'
                $RequiresMailProvider = $Rules.property -contains 'mailProvider'
                Write-Information "Processing $($Rules.Count) rules for group '$($Group.Name)'"

                if ($RequiresLicense -and $null -eq $SkuHashtable) {
                    $SkuHashtable = @{}
                    $Skus = Get-CIPPAzDataTableEntity @LicenseCacheTable -Filter "PartitionKey eq 'sku' and Timestamp ge datetime'$( (Get-Date).ToUniversalTime().AddHours(-8).ToString('yyyy-MM-ddTHH:mm:ssZ') )'"
                    foreach ($Sku in $Skus) {
                        # A tenant without licences is cached as an empty row
                        if (-not $Sku.JSON) { $SkuHashtable[$Sku.RowKey] = @(); continue }
                        try { $SkuHashtable[$Sku.RowKey] = @(($Sku.JSON | ConvertFrom-Json).skuId) } catch { Write-Information "Skipping unreadable licence cache row $($Sku.RowKey)" }
                    }
                }

                if ($RequiresGdapAge) {
                    if (-not $GdapFetchAttempted) {
                        $GdapFetchAttempted = $true
                        try {
                            $Relationships = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/tenantRelationships/delegatedAdminRelationships?`$top=300" -tenantid $env:TenantID -NoAuthCheck $true -ComplexFilter
                            $Now = (Get-Date).ToUniversalTime()
                            $AgeMap = @{}
                            foreach ($Relationship in $Relationships) {
                                $RelCustomerId = [string]$Relationship.customer.tenantId
                                if ([string]::IsNullOrEmpty($RelCustomerId) -or -not $Relationship.activatedDateTime) { continue }
                                if ($Relationship.status -in @('terminated', 'expired')) { continue }
                                $AgeDays = [int][math]::Floor(($Now - ([datetime]$Relationship.activatedDateTime).ToUniversalTime()).TotalDays)
                                # Oldest active relationship wins - relationship age should not reset
                                # when an additional/replacement relationship is accepted later.
                                if (-not $AgeMap.ContainsKey($RelCustomerId) -or $AgeMap[$RelCustomerId] -lt $AgeDays) {
                                    $AgeMap[$RelCustomerId] = $AgeDays
                                }
                            }
                            $GdapAgeByCustomer = $AgeMap
                        } catch {
                            Write-LogMessage -API 'TenantGroups' -message "Failed to get GDAP relationships for dynamic group evaluation: $((Get-NormalizedError -Message $_.Exception.Message))" -sev Error
                        }
                    }
                    if ($null -eq $GdapAgeByCustomer) {
                        throw 'Could not retrieve GDAP relationships, skipping this group so existing membership is preserved.'
                    }
                }

                if ($RequiresMailProvider -and $null -eq $MailProviderByCustomer) {
                    # Default domain's Domain Analyser result per tenant; tenants without one are left unevaluated below
                    $DomainTable = Get-CippTable -tablename 'Domains'
                    $DomainRows = Get-CIPPAzDataTableEntity @DomainTable -Filter "PartitionKey eq 'TenantDomains'" -Property 'RowKey', 'TenantGUID', 'TenantDetails', 'DomainAnalyser'
                    $ProviderMap = @{}
                    foreach ($DomainRow in $DomainRows) {
                        if (-not $DomainRow.TenantGUID -or -not $DomainRow.TenantDetails -or -not $DomainRow.DomainAnalyser) { continue }
                        try {
                            $DomainDetails = $DomainRow.TenantDetails | ConvertFrom-Json
                            if ($DomainDetails.IsDefault -ne $true) { continue }
                            $Provider = [string](($DomainRow.DomainAnalyser | ConvertFrom-Json).MailProvider)
                        } catch { continue }
                        if ($Provider) { $ProviderMap[[string]$DomainRow.TenantGUID] = $Provider }
                    }
                    $MailProviderByCustomer = $ProviderMap
                }

                # Tenants whose data could not be read are left out of the evaluation and keep their
                # current membership: empty data would read as 'has nothing' and move them.
                $UnevaluatedIds = [System.Collections.Generic.List[string]]::new()
                $TenantObj = foreach ($Tenant in $AllTenants) {
                    $SKUId = @()
                    $ServicePlans = @()
                    $TenantVariables = @{}
                    $FetchFailed = $false

                    if ($RequiresLicense) {
                        if ($SkuHashtable.ContainsKey($Tenant.customerId)) {
                            Write-Information "Using cached licenses for tenant $($Tenant.defaultDomainName)"
                            $SKUId = $SkuHashtable[$Tenant.customerId]
                        } else {
                            Write-Information "Fetching licenses for tenant $($Tenant.defaultDomainName)"
                            try {
                                $LicenseInfo = New-GraphGetRequest -uri 'https://graph.microsoft.com/v1.0/subscribedSkus' -TenantId $Tenant.defaultDomainName
                                # Cache the result
                                $CacheEntity = @{
                                    PartitionKey = 'sku'
                                    RowKey       = [string]$Tenant.customerId
                                    JSON         = [string]($LicenseInfo | ConvertTo-Json -Depth 5 -Compress)
                                }
                                Add-CIPPAzDataTableEntity @LicenseCacheTable -Entity $CacheEntity -Force
                                $SKUId = @($LicenseInfo.skuId)
                                $SkuHashtable[$Tenant.customerId] = $SKUId
                            } catch {
                                $FetchFailed = $true
                                Write-LogMessage -API 'TenantGroups' -message 'Error getting licenses' -Tenant $Tenant.defaultDomainName -sev Warning -LogData (Get-CippException -Exception $_)
                            }
                        }
                    }

                    # Fetch custom variables for this tenant if any rules use customVariable
                    if ($RequiresCustomVariables) {
                        try {
                            $TenantVariables = Get-CIPPTenantVariables -TenantFilter $Tenant.customerId -IncludeGlobal
                        } catch {
                            $FetchFailed = $true
                            Write-Information "Error fetching custom variables for tenant $($Tenant.defaultDomainName): $($_.Exception.Message)"
                            Write-LogMessage -API 'TenantGroups' -message 'Error getting tenant variables' -Tenant $Tenant.defaultDomainName -sev Warning -LogData (Get-CippException -Exception $_)
                        }
                    }

                    if ($RequiresServicePlans) {
                        try {
                            $ServicePlans = (Get-CIPPTenantCapabilities -TenantFilter $Tenant.defaultDomainName).psobject.properties.name
                        } catch {
                            $FetchFailed = $true
                            Write-Information "Error fetching capabilities for tenant $($Tenant.defaultDomainName): $($_.Exception.Message)"
                            Write-LogMessage -API 'TenantGroups' -message 'Error getting tenant capabilities' -Tenant $Tenant.defaultDomainName -sev Warning -LogData (Get-CippException -Exception $_)
                        }
                    }

                    $MailProvider = $null
                    if ($RequiresMailProvider) {
                        if ($MailProviderByCustomer.ContainsKey([string]$Tenant.customerId)) {
                            $MailProvider = $MailProviderByCustomer[[string]$Tenant.customerId]
                        } else {
                            $FetchFailed = $true
                        }
                    }

                    if ($FetchFailed) {
                        $UnevaluatedIds.Add([string]$Tenant.customerId)
                        continue
                    }

                    [pscustomobject]@{
                        customerId               = $Tenant.customerId
                        defaultDomainName        = $Tenant.defaultDomainName
                        displayName              = $Tenant.displayName
                        skuId                    = $SKUId
                        servicePlans             = $ServicePlans
                        delegatedPrivilegeStatus = $Tenant.delegatedPrivilegeStatus
                        customVariables          = $TenantVariables
                        mailProvider             = $MailProvider
                        gdapRelationshipAgeDays  = if ($GdapAgeByCustomer -and $GdapAgeByCustomer.ContainsKey([string]$Tenant.customerId)) { $GdapAgeByCustomer[[string]$Tenant.customerId] } else { $null }
                    }
                }
                # Evaluate rules safely using Test-CIPPDynamicGroupFilter with AND/OR logic
                $RuleLogic = if ($Group.RuleLogic -eq 'or') { 'or' } else { 'and' }

                # Build sanitized condition strings from validated rules
                $WhereConditions = foreach ($rule in $Rules) {
                    $condition = Test-CIPPDynamicGroupFilter -Rule $rule -TenantGroupMembersCache $script:TenantGroupMembersCache
                    if ($null -eq $condition) {
                        # Dropping a rule changes what the others select (wider under AND, narrower under OR)
                        throw "Invalid rule, skipping this group so existing membership is preserved: $($rule | ConvertTo-Json -Compress)"
                    }
                    $condition
                }

                if (!$WhereConditions) {
                    throw 'Generating the conditions failed. All rules were invalid or empty.'
                }

                $LogicOperator = if ($RuleLogic -eq 'or') { ' -or ' } else { ' -and ' }
                $WhereString = $WhereConditions -join $LogicOperator
                Write-Information "Evaluating tenants with sanitized condition: $WhereString"
                Write-LogMessage -API 'TenantGroups' -message "Evaluating tenants for group '$($Group.Name)' with condition: $WhereString" -sev Info

                $ScriptBlock = [ScriptBlock]::Create($WhereString)
                $MatchingTenants = $TenantObj | Where-Object $ScriptBlock

                if ($Group.ExcludePartnerTenant -eq $true -and $env:TenantID) {
                    $BeforeCount = ($MatchingTenants | Measure-Object).Count
                    $PartnerIds = @((Get-CIPPPartnerTenant).RowKey)
                    $MatchingTenants = @($MatchingTenants | Where-Object { $_.customerId -notin $PartnerIds -and $_.isPartnerTenantRow -ne $true })
                    $RemovedCount = $BeforeCount - ($MatchingTenants | Measure-Object).Count
                    if ($RemovedCount -gt 0) {
                        Write-Information "ExcludePartnerTenant is enabled for group '$($Group.Name)'; removed $RemovedCount partner tenant from results"
                    }
                }

                Write-Information "Found $($MatchingTenants.Count) matching tenants for group '$($Group.Name)'"

                $CurrentMembers = @($AllGroupMembers | Where-Object { $_.GroupId -eq $Group.RowKey -and (-not $TenantFilter -or $_.customerId -eq $TenantFilter) })
                $CurrentMemberIds = $CurrentMembers.customerId
                $NewMemberIds = $MatchingTenants.customerId

                $ToAdd = $NewMemberIds | Where-Object { $_ -notin $CurrentMemberIds }
                $ToRemove = $CurrentMemberIds | Where-Object { $_ -notin $NewMemberIds -and $_ -notin $UnevaluatedIds }

                foreach ($TenantId in $ToAdd) {
                    $TenantInfo = $AllTenants | Where-Object { $_.customerId -eq $TenantId }
                    $MemberEntity = @{
                        PartitionKey = 'Member'
                        RowKey       = '{0}-{1}' -f $Group.RowKey, $TenantId
                        GroupId      = $Group.RowKey
                        customerId   = "$TenantId"
                    }
                    Add-CIPPAzDataTableEntity @MembersTable -Entity $MemberEntity -Force
                    Write-LogMessage -API 'TenantGroups' -message "Added tenant '$($TenantInfo.displayName)' to dynamic group '$($Group.Name)'" -sev Info
                    $TotalMembersAdded++
                }

                foreach ($TenantId in $ToRemove) {
                    $TenantInfo = $AllTenants | Where-Object { $_.customerId -eq $TenantId }
                    $MemberToRemove = $CurrentMembers | Where-Object { $_.customerId -eq $TenantId }
                    if ($MemberToRemove) {
                        Remove-CIPPAzDataTableEntity @MembersTable -Entity $MemberToRemove -Force
                        Write-LogMessage -API 'TenantGroups' -message "Removed tenant '$($TenantInfo.displayName)' from dynamic group '$($Group.Name)'" -sev Info
                        $TotalMembersRemoved++
                    }
                }

                $GroupsProcessed++
                Write-LogMessage -API 'TenantGroups' -message "Group '$($Group.Name)' updated: +$($ToAdd.Count) members, -$($ToRemove.Count) members$(if ($UnevaluatedIds.Count) { ", $($UnevaluatedIds.Count) tenants not evaluated (data unavailable)" })" -sev Info

            } catch {
                $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
                Write-LogMessage -API 'TenantGroups' -message "Failed to process group '$($Group.Name)': $ErrorMessage" -sev Error
            }
        }

        Write-LogMessage -API 'TenantGroups' -message "Dynamic tenant group update completed. Groups processed: $GroupsProcessed, Members added: $TotalMembersAdded, Members removed: $TotalMembersRemoved" -sev Info

        # Bust the TenantGroups cache so subsequent calls reflect the changes made above
        Get-TenantGroups -SkipCache | Out-Null

        # Roles scoped to a tenant group resolve through this membership, so the cached access
        # scope rules are stale too. Only worth the write when membership actually moved.
        if ($TotalMembersAdded -gt 0 -or $TotalMembersRemoved -gt 0) {
            Clear-CippAccessScopeCache
        }

        return @{
            MembersAdded    = $TotalMembersAdded
            MembersRemoved  = $TotalMembersRemoved
            GroupsProcessed = $GroupsProcessed
        }

    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        Write-LogMessage -API 'TenantGroups' -message "Failed to update dynamic tenant groups: $ErrorMessage" -sev Error
        throw
    }
}

