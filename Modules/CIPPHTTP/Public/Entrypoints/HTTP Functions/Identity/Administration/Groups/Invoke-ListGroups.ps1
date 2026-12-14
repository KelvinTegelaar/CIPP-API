function Invoke-ListGroups {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Identity.Group.Read
    .DESCRIPTION
        Lists Entra ID groups for a tenant, including group members and owners. Supports UseReportDB=true query parameter to retrieve cached data from the reporting database for significantly better performance, especially when querying AllTenants. When manualPagination is also set on a cached read, one page is returned per request as { Results, Metadata } with a continuation token in Metadata.nextLink.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter
    $GroupID = $Request.Query.groupID
    # Type of the group named by groupID, used to pick the owners lookup. This does NOT filter the group list.
    $GroupType = $Request.Query.groupType
    # Return the members of the group named by groupID instead of the group list. Requires groupID.
    $Members = $Request.Query.members -eq $true
    # Return the owners of the group named by groupID instead of the group list. Requires groupID.
    $Owners = $Request.Query.owners -eq $true
    # Return who holds Send As and Send on Behalf on the group named by groupID. Mail-enabled groups only.
    $SendPermissions = $Request.Query.sendPermissions -eq $true

    # Expand each listed group's members inline. Graph allows only one expand, and members wins over owners.
    $ExpandMembers = $Request.Query.expandMembers -eq $true
    # Expand each listed group's owners inline. Ignored when expandMembers is also set.
    $ExpandOwners = $Request.Query.expandOwners -eq $true
    # Serve from the reporting database cache instead of live Graph. Much faster, especially for AllTenants.
    $UseReportDB = $Request.Query.UseReportDB -eq $true
    # Return one page per request as { Results, Metadata } with a continuation token in Metadata.nextLink; cached reads only.
    $ManualPagination = $Request.Query.manualPagination -and [System.Convert]::ToBoolean($Request.Query.manualPagination)

    # members/owners read groups/<groupID>/..., so without a groupID the URL collapses to
    # groups//members and the failure surfaces as an opaque parameter binding error.
    if (($Members -or $Owners) -and -not $GroupID) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = "The 'members' and 'owners' parameters require 'groupID' to be set." }
            })
    }

    # Cache path: list view only — skip when fetching a specific group's details
    if ((-not $GroupID) -and (-not $Members) -and (-not $Owners) -and ($TenantFilter -eq 'AllTenants' -or $UseReportDB)) {
        try {
            if ($ManualPagination) {
                # Rows per page, clamped between 100 and 5000. Defaults to 2000: the stored rows
                # still carry full member arrays, which the server reads even though the page drops them.
                $PageSize = 2000
                if ($Request.Query.PageSize -as [int]) {
                    $PageSize = [Math]::Min([Math]::Max([int]$Request.Query.PageSize, 100), 5000)
                }
                # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                # Stream the cached blobs as raw JSON so member arrays are never re-parsed here.
                $Page = Get-CIPPGroupsReport -TenantFilter $TenantFilter -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -AsRawJson -ErrorAction Stop
                $Metadata = @{}
                if ($Page.NextToken) { $Metadata.nextLink = $Page.NextToken }
                $MetadataJson = ConvertTo-Json -InputObject $Metadata -Depth 5 -Compress
                return ([HttpResponseContext]@{
                        StatusCode  = [HttpStatusCode]::OK
                        ContentType = 'application/json'
                        Body        = '{"Results":' + $Page.CippPagedJson + ',"Metadata":' + $MetadataJson + '}'
                    })
            }
            $GraphRequest = Get-CIPPGroupsReport -TenantFilter $TenantFilter -ErrorAction Stop
            $StatusCode = [HttpStatusCode]::OK
        } catch {
            $StatusCode = [HttpStatusCode]::InternalServerError
            $GraphRequest = $_.Exception.Message
        }
        return ([HttpResponseContext]@{ StatusCode = $StatusCode; Body = @($GraphRequest) })
    }

    $SelectString = 'id,createdDateTime,displayName,description,mail,mailEnabled,mailNickname,resourceProvisioningOptions,securityEnabled,visibility,organizationId,onPremisesSamAccountName,membershipRule,groupTypes,onPremisesSyncEnabled,resourceProvisioningOptions,assignedLicenses,userPrincipalName,licenseProcessingState,membershipRuleProcessingState,isHardDeleteProtectionEnabled'
    # Graph allows only one navigational $expand on groups; members wins if both are requested
    if ($ExpandMembers) {
        $SelectString = '{0}&$expand=members($select=userPrincipalName)' -f $SelectString
    } elseif ($ExpandOwners) {
        $SelectString = '{0}&$expand=owners($select=userPrincipalName)' -f $SelectString
    }


    $BulkRequestArrayList = [System.Collections.Generic.List[object]]::new()

    if ($Request.Query.GroupID) {
        $SelectString = 'id,createdDateTime,displayName,description,mail,mailEnabled,mailNickname,resourceProvisioningOptions,securityEnabled,visibility,organizationId,onPremisesSamAccountName,membershipRule,groupTypes,assignedLicenses,userPrincipalName,onPremisesSyncEnabled,licenseProcessingState,isHardDeleteProtectionEnabled'
        $BulkRequestArrayList.add(@{
                id     = 1
                method = 'GET'
                url    = "groups/$($GroupID)?`$select=$SelectString"
            })
    }
    if ($Members) {
        $SelectString = 'id,userPrincipalName,displayName,hideFromOutlookClients,hideFromAddressLists,mail,mailEnabled,mailNickname,resourceProvisioningOptions,securityEnabled,visibility,organizationId,onPremisesSamAccountName,membershipRule,operatingSystem'
        $BulkRequestArrayList.add(@{
                id     = 2
                method = 'GET'
                url    = "groups/$($GroupID)/members?`$top=999&select=$SelectString"
            })
    }

    if ($Owners) {
        if ($GroupType -ne 'Distribution List' -and $GroupType -ne 'Mail-Enabled Security') {
            $SelectString = 'id,userPrincipalName,displayName,hideFromOutlookClients,hideFromAddressLists,mail,mailEnabled,mailNickname,resourceProvisioningOptions,securityEnabled,visibility,organizationId,onPremisesSamAccountName,membershipRule'
            $BulkRequestArrayList.add(@{
                    id     = 3
                    method = 'GET'
                    url    = "groups/$($GroupID)/owners?`$top=999&select=$SelectString"
                })
        } else {
            $ManagedBy = @(New-ExoRequest -cmdlet 'Get-DistributionGroup' -tenantid $TenantFilter -cmdParams @{Identity = $GroupID } -Select 'ManagedBy' -useSystemMailbox $true | Select-Object -ExpandProperty ManagedBy)
        }
    }

    $SendOnBehalfIds = @()
    if ($GroupType -eq 'Distribution List' -or $GroupType -eq 'Mail-Enabled Security') {
        # get the outside the organization RequireSenderAuthenticationEnabled setting
        $DistributionGroupInfo = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DistributionGroup' -cmdParams @{Identity = $GroupID } -Select 'RequireSenderAuthenticationEnabled,GrantSendOnBehalfTo,EmailAddresses' -useSystemMailbox $true
        $OnlyAllowInternal = $DistributionGroupInfo.RequireSenderAuthenticationEnabled
        $SendOnBehalfIds = @($DistributionGroupInfo.GrantSendOnBehalfTo | Where-Object { $_ })
    } elseif ($GroupType -eq 'Microsoft 365') {
        $UnifiedGroupInfo = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-UnifiedGroup' -cmdParams @{Identity = $GroupID } -Select 'RequireSenderAuthenticationEnabled,subscriptionEnabled,AutoSubscribeNewMembers,HiddenFromExchangeClientsEnabled,GrantSendOnBehalfTo,EmailAddresses' -useSystemMailbox $true
        $OnlyAllowInternal = $UnifiedGroupInfo.RequireSenderAuthenticationEnabled
        $SendOnBehalfIds = @($UnifiedGroupInfo.GrantSendOnBehalfTo | Where-Object { $_ })
    } else {
        $OnlyAllowInternal = $null
    }

    $IsMailEnabledGroup = $GroupType -in @('Distribution List', 'Mail-Enabled Security', 'Microsoft 365')
    $SendAs = $null
    $SendOnBehalf = $null
    if ($SendPermissions -and $GroupID -and $IsMailEnabledGroup) {
        # A failed lookup must not take the rest of the edit page down with it
        try {
            $SendAs = @(
                New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RecipientPermission' -cmdParams @{ Identity = $GroupID } -Select 'Trustee,AccessRights' -ErrorAction Stop |
                    Where-Object { $_.AccessRights -contains 'SendAs' -and $_.Trustee -and $_.Trustee -notlike 'NT AUTHORITY\*' } |
                    ForEach-Object { [PSCustomObject]@{ Trustee = $_.Trustee } } |
                    Sort-Object Trustee
            )
        } catch {
            Write-Warning "Could not read Send As permissions for group $($GroupID): $($_.Exception.Message)"
        }
        if ($SendOnBehalfIds.Count -gt 0) {
            # GrantSendOnBehalfTo holds directory object ids; resolved alongside the other bulk lookups
            $BulkRequestArrayList.add(@{
                    id      = 4
                    method  = 'POST'
                    url     = 'directoryObjects/getByIds'
                    body    = @{
                        ids = @($SendOnBehalfIds)
                    }
                    headers = @{
                        'Content-Type' = 'application/json'
                    }
                })
        }
    }

    if ($GroupType -eq 'Microsoft 365') {
        if ($UnifiedGroupInfo.subscriptionEnabled -eq $true -and $UnifiedGroupInfo.AutoSubscribeNewMembers -eq $true) { $SendCopies = $true } else { $SendCopies = $false }
    } else {
        $SendCopies = $null
    }

    try {
        if ($BulkRequestArrayList.Count -gt 0) {
            $RawGraphRequest = New-GraphBulkRequest -tenantid $TenantFilter -scope 'https://graph.microsoft.com/.default' -Requests @($BulkRequestArrayList) -asapp $true
            # ManagedBy can hold ids or names; one that does not resolve is kept under its Exchange value
            $ManagedByOwners = if ($ManagedBy.Count -gt 0) {
                foreach ($Owner in (Resolve-CIPPDirectoryId -Identity $ManagedBy -TenantFilter $TenantFilter)) {
                    [PSCustomObject]@{
                        '@odata.type'     = $Owner.ODataType
                        id                = $Owner.Id ?? $Owner.Input
                        displayName       = $Owner.DisplayName ?? $Owner.Label
                        userPrincipalName = $Owner.UserPrincipalName
                        mail              = $Owner.Mail
                    }
                }
            }
            # Assigned outside the object so a single holder still serialises as an array
            if ($SendPermissions -and $IsMailEnabledGroup) {
                $SendOnBehalf = @(($RawGraphRequest | Where-Object { $_.id -eq 4 }).body.value | Where-Object { $_ } | Select-Object id, displayName, userPrincipalName, mail | Sort-Object displayName)
            }
            $GraphRequest = [PSCustomObject]@{
                groupInfo              = ($RawGraphRequest | Where-Object { $_.id -eq 1 }).body | Select-Object *, @{ Name = 'primDomain'; Expression = { $_.mail -split '@' | Select-Object -Last 1 } },
                @{Name = 'teamsEnabled'; Expression = { if ($_.resourceProvisioningOptions -like '*Team*') { $true } else { $false } } },
                @{Name = 'groupType'; Expression = {
                        if ($_.groupTypes -contains 'Unified') { 'Microsoft 365' }
                        elseif ($_.mailEnabled -and $_.securityEnabled) { 'Mail-Enabled Security' }
                        elseif (-not $_.mailEnabled -and $_.securityEnabled) { 'Security' }
                        elseif (([string]::isNullOrEmpty($_.groupTypes)) -and ($_.mailEnabled) -and (-not $_.securityEnabled)) { 'Distribution List' }
                    }
                },
                @{Name = 'calculatedGroupType'; Expression = {
                        if ($_.groupTypes -contains 'Unified') { 'm365' }
                        elseif ($_.mailEnabled -and $_.securityEnabled) { 'security' }
                        elseif (-not $_.mailEnabled -and $_.securityEnabled) { 'generic' }
                        elseif (([string]::isNullOrEmpty($_.groupTypes)) -and ($_.mailEnabled) -and (-not $_.securityEnabled)) { 'distributionList' }
                    }
                },
                @{Name = 'dynamicGroupBool'; Expression = { if ($_.groupTypes -contains 'DynamicMembership') { $true } else { $false } } }
                members                = @(($RawGraphRequest | Where-Object { $_.id -eq 2 }).body.value | Sort-Object displayName)
                owners                 = @(@(($RawGraphRequest | Where-Object { $_.id -eq 3 }).body.value) + @($ManagedByOwners) | Where-Object { $_ } | Sort-Object displayName)
                allowExternal          = (!$OnlyAllowInternal)
                sendCopies             = $SendCopies
                hideFromOutlookClients = if ($GroupType -eq 'Microsoft 365') { $UnifiedGroupInfo.HiddenFromExchangeClientsEnabled } else { $null }
                # Read from Exchange, where aliases are written; Entra's proxyAddresses lags behind it
                emailAddresses         = @(($UnifiedGroupInfo ?? $DistributionGroupInfo).EmailAddresses | Where-Object { $_ })
                sendAs                 = $SendAs
                sendOnBehalf           = $SendOnBehalf
                SID                    = (Convert-AzureAdObjectIdToSid -ObjectID $((($RawGraphRequest | Where-Object { $_.id -eq 1 }).body).id))
            }
        } else {
            # Reached only for the plain list view: a groupID, members or owners request all
            # add a bulk sub-request above, so this branch always means "every group in the
            # tenant". The URL previously interpolated $GroupID and $Members, both necessarily
            # empty here, which produced 'groups//' and only worked because Graph tolerated it.
            # membersCsv/ownersCsv are computed from the expanded navigation property, so emit
            # them only when that expand was requested - otherwise they ride along always-empty
            # and surface as permanently blank columns in the UI and exports.
            $GroupProperties = [System.Collections.Generic.List[object]]::new()
            $GroupProperties.Add('*')
            $GroupProperties.Add(@{ Name = 'primDomain'; Expression = { $_.mail -split '@' | Select-Object -Last 1 } })
            if ($ExpandMembers) {
                $GroupProperties.Add(@{Name = 'membersCsv'; Expression = { $_.members.userPrincipalName -join ',' } })
            }
            if ($ExpandOwners -and -not $ExpandMembers) {
                # hasOwner only - ownersCsv is deliberately not emitted here. Populating it would
                # make subTableShowsCachedColumn() (frontend) swap the interactive "View owners"
                # button (Add/Remove Owner actions) for a read-only CSV column tenant-wide, since
                # that check only looks at whether the field is populated, not which caller asked
                # for it.
                $GroupProperties.Add(@{Name = 'hasOwner'; Expression = { $_.owners.Count -gt 0 } })
            }
            $GroupProperties.Add(@{Name = 'teamsEnabled'; Expression = { if ($_.resourceProvisioningOptions -like '*Team*') { $true }else { $false } } })
            $GroupProperties.Add(@{Name = 'groupType'; Expression = {
                    if ($_.groupTypes -contains 'Unified') { 'Microsoft 365' }
                    elseif ($_.mailEnabled -and $_.securityEnabled) { 'Mail-Enabled Security' }
                    elseif (-not $_.mailEnabled -and $_.securityEnabled) { 'Security' }
                    elseif (([string]::isNullOrEmpty($_.groupTypes)) -and ($_.mailEnabled) -and (-not $_.securityEnabled)) { 'Distribution List' }
                }
            })
            $GroupProperties.Add(@{Name = 'calculatedGroupType'; Expression = {
                    if ($_.groupTypes -contains 'Unified') { 'm365' }
                    elseif ($_.mailEnabled -and $_.securityEnabled) { 'security' }
                    elseif (-not $_.mailEnabled -and $_.securityEnabled) { 'generic' }
                    elseif (([string]::isNullOrEmpty($_.groupTypes)) -and ($_.mailEnabled) -and (-not $_.securityEnabled)) { 'distributionList' }
                }
            })
            $GroupProperties.Add(@{Name = 'dynamicGroupBool'; Expression = { if ($_.groupTypes -contains 'DynamicMembership') { $true } else { $false } } })
            $GroupProperties.Add(@{Name = 'SID'; Expression = { Convert-AzureAdObjectIdToSid -ObjectID $_.id } })
            $GraphRequest = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/groups?`$top=999&select=$SelectString" -tenantid $TenantFilter | Select-Object -Property $GroupProperties
            $GraphRequest = @($GraphRequest | Sort-Object displayName)
        }

        $StatusCode = [HttpStatusCode]::OK
    } catch {
        Write-Warning $_.InvocationInfo.PositionMessage
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = [HttpStatusCode]::InternalServerError
        $GraphRequest = $ErrorMessage
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $GraphRequest
        })

}
