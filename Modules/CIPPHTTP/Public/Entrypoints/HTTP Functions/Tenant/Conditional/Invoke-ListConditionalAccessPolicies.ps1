function Invoke-ListConditionalAccessPolicies {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Tenant.ConditionalAccess.Read
    .DESCRIPTION
        Lists Conditional Access policies for a tenant with resolved display names for users, groups, applications, and locations. UseReportDB=true reads the policies from the reporting database, for one tenant or AllTenants. When manualPagination is set on an AllTenants read, one page is returned per request with a continuation token in Metadata.nextLink.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Query.tenantFilter
    # Read the policies from the reporting database instead of Graph
    $UseReportDB = $Request.Query.UseReportDB -eq $true
    # Return one page per request with a continuation token in Metadata.nextLink
    $ManualPagination = $Request.Query.manualPagination -eq $true
    try {
        # One entry per tenant: its policies, and the display names of what they reference by id
        if ($UseReportDB) {
            if ($TenantFilter -ne 'AllTenants' -and -not (Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'ConditionalAccessPolicies' -CountsOnly)) {
                throw [System.Management.Automation.ItemNotFoundException]::new('No Conditional Access policies are cached for this tenant yet. Sync the report data first.')
            }
            $ReadTenant = {
                param($Tenant)
                $Policies = @(New-CIPPDbRequest -TenantFilter $Tenant -Type 'ConditionalAccessPolicies')
                $UserIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                $GroupIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                $UsesRoles = $false; $UsesApps = $false; $UsesLocations = $false
                foreach ($cap in $Policies) {
                    foreach ($Id in @($cap.conditions.users.includeUsers; $cap.conditions.users.excludeUsers)) { if ($Id -as [guid]) { $null = $UserIds.Add([string]$Id) } }
                    foreach ($Id in @($cap.conditions.users.includeGroups; $cap.conditions.users.excludeGroups)) { if ($Id -as [guid]) { $null = $GroupIds.Add([string]$Id) } }
                    if ($cap.conditions.users.includeRoles -or $cap.conditions.users.excludeRoles) { $UsesRoles = $true }
                    if ($cap.conditions.applications.includeApplications -or $cap.conditions.applications.excludeApplications) { $UsesApps = $true }
                    if ($cap.conditions.locations.includeLocations -or $cap.conditions.locations.excludeLocations) { $UsesLocations = $true }
                }
                # Names come from the tenant's other caches
                $Names = @{}
                if ($UsesLocations) { foreach ($Item in @(New-CIPPDbRequest -TenantFilter $Tenant -Type 'NamedLocations' -Fields 'id', 'displayName')) { if ($Item.id) { $Names[[string]$Item.id] = $Item.displayName } } }
                if ($UsesRoles) { foreach ($Item in @(New-CIPPDbRequest -TenantFilter $Tenant -Type 'RoleDefinitions' -Fields 'id', 'displayName')) { if ($Item.id) { $Names[[string]$Item.id] = $Item.displayName } } }
                if ($UsesApps) { foreach ($Item in @(New-CIPPDbRequest -TenantFilter $Tenant -Type 'ServicePrincipals' -Fields 'appId', 'displayName')) { if ($Item.appId -and $Item.displayName) { $Names[[string]$Item.appId] = $Item.displayName } } }
                # One id per read keeps each a point read; OR-ed row keys scan the whole tenant partition
                foreach ($Id in $UserIds) { foreach ($Item in @(New-CIPPDbRequest -TenantFilter $Tenant -Type 'Users' -Id $Id -Fields 'displayName')) { $Names[$Id] = $Item.displayName } }
                foreach ($Id in $GroupIds) { foreach ($Item in @(New-CIPPDbRequest -TenantFilter $Tenant -Type 'Groups' -Id $Id -Fields 'displayName')) { $Names[$Id] = $Item.displayName } }
                @{ Tenant = $Tenant; Policies = $Policies; Names = $Names }
            }
            $Entries = [System.Collections.Generic.List[object]]::new()
            $NextLink = $Request.Query.nextLink
            do {
                # Rows per page, clamped between 250 and 10000. Defaults to 5000.
                $Page = Get-CIPPReportPage -TenantFilter $TenantFilter -Type 'ConditionalAccessPolicies' -PageSize ($Request.Query.PageSize -as [int]) -ContinuationToken $NextLink -Report $ReadTenant
                foreach ($Entry in $Page.Results) { $Entries.Add($Entry) }
                $NextLink = $Page.Metadata.nextLink
            } while (-not $ManualPagination -and $NextLink)
            $Metadata = if ($NextLink) { @{ nextLink = $NextLink } } else { @{} }
        } elseif ($TenantFilter -ne 'AllTenants') {
            $Requests = @(
                @{
                    id     = 'policies'
                    url    = 'identity/conditionalAccess/policies?$orderby=displayName'
                    method = 'GET'
                }
                @{
                    id     = 'namedLocations'
                    url    = 'identity/conditionalAccess/namedLocations'
                    method = 'GET'
                }
                @{
                    id     = 'applications'
                    url    = 'applications?$top=999&$select=appId,displayName'
                    method = 'GET'
                }
                @{
                    id     = 'roleDefinitions'
                    url    = 'roleManagement/directory/roleDefinitions?$select=id,displayName'
                    method = 'GET'
                }
                @{
                    id     = 'servicePrincipals'
                    url    = 'servicePrincipals?$top=999&$select=appId,displayName'
                    method = 'GET'
                }
            )

            $BulkResults = New-GraphBulkRequest -Requests $Requests -tenantid $TenantFilter -asapp $true -ErrorAction Stop
            $ById = @{}
            foreach ($Result in $BulkResults) { $ById[[string]$Result.id] = $Result }

            if ($ById['policies'].status -ge 400) {
                throw ($ById['policies'].body.error.message ?? "Graph returned status $($ById['policies'].status) listing Conditional Access policies")
            }
            $Policies = $ById['policies'].body.value

            # Names by id; the first match wins, and a service principal's name before its app registration's
            $Names = @{}
            foreach ($Item in $ById['namedLocations'].body.value) { if ($Item.id -and -not $Names.ContainsKey([string]$Item.id)) { $Names[[string]$Item.id] = $Item.displayName } }
            foreach ($Item in $ById['roleDefinitions'].body.value) { if ($Item.id -and -not $Names.ContainsKey([string]$Item.id)) { $Names[[string]$Item.id] = $Item.displayName } }
            foreach ($Item in $ById['servicePrincipals'].body.value) { if ($Item.appId -and $Item.displayName -and -not $Names.ContainsKey([string]$Item.appId)) { $Names[[string]$Item.appId] = $Item.displayName } }
            foreach ($Item in $ById['applications'].body.value) { if ($Item.appId -and -not $Names.ContainsKey([string]$Item.appId)) { $Names[[string]$Item.appId] = $Item.displayName } }

            # Only the users and groups the policies name, instead of every user and group in the tenant
            $ReferencedIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($cap in $Policies) {
                foreach ($Id in @($cap.conditions.users.includeUsers; $cap.conditions.users.excludeUsers; $cap.conditions.users.includeGroups; $cap.conditions.users.excludeGroups)) {
                    if ($Id -as [guid]) { $null = $ReferencedIds.Add([string]$Id) }
                }
            }
            if ($ReferencedIds.Count -gt 0) {
                try {
                    $Ids = [string[]]@($ReferencedIds)
                    # getByIds takes at most 1000 ids per call
                    for ($Start = 0; $Start -lt $Ids.Count; $Start += 1000) {
                        $LookupBody = ConvertTo-Json -Compress -InputObject @{ ids = @($Ids[$Start..([Math]::Min($Start + 999, $Ids.Count - 1))]); types = @('user', 'group') }
                        $Resolved = New-GraphPOSTRequest -uri 'https://graph.microsoft.com/v1.0/directoryObjects/getByIds?$select=id,displayName' -tenantid $TenantFilter -AsApp $true -body $LookupBody
                        foreach ($Object in @($Resolved.value)) { $Names[[string]$Object.id] = $Object.displayName }
                    }
                } catch {
                    Write-Information "Could not resolve Conditional Access user and group names for $TenantFilter`: $($_.Exception.Message)"
                }
            }
            $Entries = @(@{ Tenant = $TenantFilter; Policies = $Policies; Names = $Names })
        } else {
            # AllTenants functionality
            $Entries = @()
            $Table = Get-CIPPTable -TableName cacheCAPolicies
            $PartitionKey = 'CAPolicy'
            # Return one page per request with a continuation token in Metadata.nextLink; AllTenants reads only.
            if ($ManualPagination) {
                # Rows per page, clamped between 250 and 10000. Defaults to 5000.
                $PageSize = 5000
                if ($Request.Query.PageSize -as [int]) {
                    $PageSize = [Math]::Min([Math]::Max([int]$Request.Query.PageSize, 250), 10000)
                }
                $FreshClause = "Timestamp ge datetime'{0}'" -f (Get-Date).AddMinutes(-60).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffK')
                # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                $Page = Get-CIPPPagedTableRows -Table $Table -PartitionKeys @($PartitionKey) -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -ExtraFilterClauses @($FreshClause)
                $Rows = @($Page.Rows)
            } else {
                $Filter = "PartitionKey eq '$PartitionKey'"
                $Rows = Get-CIPPAzDataTableEntity @Table -filter $Filter | Where-Object -Property Timestamp -GT (Get-Date).AddMinutes(-60)
            }
            $QueueReference = '{0}-{1}' -f $TenantFilter, $PartitionKey
            $RunningQueue = Get-CIPPQueueData -Reference $QueueReference | Where-Object { $_.Status -notmatch 'Completed' -and $_.Status -notmatch 'Failed' }
            # If a queue is running, we will not start a new one
            if ($RunningQueue) {
                $Metadata = [PSCustomObject]@{
                    QueueMessage = 'Still loading data for all tenants. Please check back in a few more minutes'
                    QueueId      = $RunningQueue.RowKey
                }
            } elseif (!$Rows -and !$RunningQueue -and !$Request.Query.nextLink) {
                # If no rows are found and no queue is running, we will start a new one
                $TenantList = Get-Tenants -IncludeErrors
                $Queue = New-CippQueueEntry -Name 'Conditional Access Policies - All Tenants' -Link '/tenant/conditional/list-policies?customerId=AllTenants' -Reference $QueueReference -TotalTasks ($TenantList | Measure-Object).Count
                $Metadata = [PSCustomObject]@{
                    QueueMessage = 'Loading data for all tenants. Please check back in a few minutes'
                    QueueId      = $Queue.RowKey
                }
                $InputObject = [PSCustomObject]@{
                    OrchestratorName = 'CAPoliciesOrchestrator'
                    QueueFunction    = @{
                        FunctionName = 'GetTenants'
                        QueueId      = $Queue.RowKey
                        TenantParams = @{
                            IncludeErrors = $true
                        }
                        DurableName  = 'ListConditionalAccessPoliciesAllTenants'
                    }
                    SkipLog          = $true
                }
                Start-CIPPOrchestrator -InputObject $InputObject | Out-Null
            } else {
                $Metadata = [PSCustomObject]@{
                    QueueId = $RunningQueue.RowKey ?? $null
                }
                if ($ManualPagination -and $Page.NextToken) {
                    $Metadata | Add-Member -NotePropertyName 'nextLink' -NotePropertyValue $Page.NextToken
                }
                # Each cached Policy blob is already the final shape; stitch the allowed rows
                # into Results verbatim instead of parsing and letting Craft re-serialize.
                $AllowedRows = @($Rows | Select-CippAllowedTenantData -TenantProperty 'Tenant')
                $JsonParts = [System.Collections.Generic.List[string]]::new($AllowedRows.Count)
                foreach ($Row in $AllowedRows) {
                    $Blob = [string]$Row.Policy
                    if ([string]::IsNullOrWhiteSpace($Blob)) { continue }
                    $Blob = $Blob.Trim()
                    if ($Blob[0] -eq '{' -or $Blob[0] -eq '[') { $JsonParts.Add($Blob) }
                }
                $ResultsJson = '[' + ($JsonParts -join ',') + ']'
                $MetadataJson = ConvertTo-Json -InputObject $Metadata -Depth 5 -Compress
                return ([HttpResponseContext]@{
                        StatusCode  = [HttpStatusCode]::OK
                        ContentType = 'application/json'
                        Body        = '{"Results":' + $ResultsJson + ',"Metadata":' + $MetadataJson + '}'
                    })
            }
        }

        $GraphRequest = foreach ($Entry in $Entries) {
            $Names = $Entry.Names
            foreach ($cap in $Entry.Policies) {
                [PSCustomObject]@{
                    id                                          = $cap.id
                    displayName                                 = $cap.displayName
                    customer                                    = $cap.Customer
                    Tenant                                      = $Entry.Tenant
                    createdDateTime                             = $(if (![string]::IsNullOrEmpty($cap.createdDateTime)) { [datetime]$cap.createdDateTime } else { '' })
                    modifiedDateTime                            = $(if (![string]::IsNullOrEmpty($cap.modifiedDateTime)) { [datetime]$cap.modifiedDateTime }else { '' })
                    state                                       = $cap.state
                    clientAppTypes                              = ($cap.conditions.clientAppTypes) -join ','
                    includePlatforms                            = ($cap.conditions.platforms.includePlatforms) -join ','
                    excludePlatforms                            = ($cap.conditions.platforms.excludePlatforms) -join ','
                    includeLocations                            = ($cap.conditions.locations.includeLocations | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { $_ } }) -join ','
                    excludeLocations                            = ($cap.conditions.locations.excludeLocations | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { $_ } }) -join ','
                    includeApplications                         = ($cap.conditions.applications.includeApplications | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { '' } }) -join ','
                    excludeApplications                         = ($cap.conditions.applications.excludeApplications | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { '' } }) -join ','
                    includeUserActions                          = ($cap.conditions.applications.includeUserActions | Out-String)
                    includeAuthenticationContextClassReferences = ($cap.conditions.applications.includeAuthenticationContextClassReferences | Out-String)
                    includeUsers                                = ($cap.conditions.users.includeUsers | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { $_ } }) | Out-String
                    excludeUsers                                = ($cap.conditions.users.excludeUsers | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { $_ } }) | Out-String
                    includeGroups                               = ($cap.conditions.users.includeGroups | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { 'No Data' } }) | Out-String
                    excludeGroups                               = ($cap.conditions.users.excludeGroups | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { 'No Data' } }) | Out-String
                    includeRoles                                = ($cap.conditions.users.includeRoles | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { $_ } }) | Out-String
                    excludeRoles                                = ($cap.conditions.users.excludeRoles | ForEach-Object { if ($_ -eq 'All') { 'All' } elseif ($Names["$_"]) { $Names["$_"] } else { $_ } }) | Out-String
                    grantControlsOperator                       = ($cap.grantControls.operator) -join ','
                    builtInControls                             = ($cap.grantControls.builtInControls) -join ','
                    customAuthenticationFactors                 = ($cap.grantControls.customAuthenticationFactors) -join ','
                    termsOfUse                                  = ($cap.grantControls.termsOfUse) -join ','
                    rawjson                                     = ($cap | ConvertTo-Json -Depth 100)
                }
            }
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = $ErrorMessage
    }

    if (!$Body) {
        $StatusCode = [HttpStatusCode]::OK
        $Body = [PSCustomObject]@{
            Results  = @($GraphRequest | Where-Object -Property id -NE $null)
            Metadata = $Metadata
        }
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
