function Get-CIPPSharePointSiteUsageRows {
    <#
    .SYNOPSIS
        Builds SharePoint site listing and usage rows from SPO admin RLD plus Graph enrichment.

    .DESCRIPTION
        Active sites and usage metrics come from SPO admin RenderAdminListData, read once per geo
        on Multi-Geo tenants. Graph getAllSites supplies webId, composite ids and the geo hosts; an optional Get-CIPPSPOSite pass adds file-level archive
        fields; a Graph lists bulk pass fills AutoMapUrl. Used by the site usage cache collector
        and the live Invoke-ListSites SharePoint path.

    .PARAMETER TenantFilter
        Tenant to query.

    .PARAMETER IncludeArchive
        When set, merges ArchivedFileDiskUsed and AllowFileArchive from Get-CIPPSPOSite.

    .PARAMETER LogApi
        API name passed to Write-LogMessage for warnings and errors.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,

        [switch]$IncludeArchive,

        [string]$LogApi = 'SharePointSiteUsage'
    )

    $Tenant = Get-Tenants -TenantFilter $TenantFilter
    $TenantId = $Tenant.customerId
    $ReportRefreshDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

    $SharePointInfo = Get-SharePointAdminLink -Public $false -tenantFilter $TenantFilter

    $GraphBulk = New-GraphBulkRequest -tenantid $TenantFilter -Requests @(
        @{
            id     = 'listAllSites'
            method = 'GET'
            url    = "sites/getAllSites?`$filter=isPersonalSite eq false&`$select=id,createdDateTime,displayName,isPersonalSite,webUrl,sharepointIds,siteCollection&`$top=999"
        }
    ) -asapp $true
    $SitesResponse = @($GraphBulk | Where-Object { $_.id -eq 'listAllSites' }) | Select-Object -First 1
    if ($null -eq $SitesResponse) {
        throw 'getAllSites response missing from Graph bulk batch'
    }
    if ($SitesResponse.status -and $SitesResponse.status -ne 200) {
        throw ($SitesResponse.body.error.message ?? "getAllSites failed with status $($SitesResponse.status)")
    }

    $GraphBySiteId = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $GraphByWebUrl = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    # Each geo of a Multi-Geo tenant has its own host and admin centre; getAllSites spans them all.
    $AdminUrlByHost = @{}
    $DataLocationByHost = @{}
    $AdminUrls = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$AdminUrls.Add($SharePointInfo.AdminUrl)
    foreach ($GraphSite in @($SitesResponse.body.value)) {
        if ($null -eq $GraphSite) { continue }
        $Guid = [string]$GraphSite.sharepointIds.siteId
        if (-not [string]::IsNullOrWhiteSpace($Guid)) {
            $GraphBySiteId[$Guid.Trim('{}').ToLowerInvariant()] = $GraphSite
        }
        if (-not [string]::IsNullOrWhiteSpace($GraphSite.webUrl)) {
            $GraphByWebUrl[$GraphSite.webUrl.TrimEnd('/').ToLowerInvariant()] = $GraphSite
            $SiteHost = ([uri]$GraphSite.webUrl).Host
            if (-not $AdminUrlByHost.ContainsKey($SiteHost)) {
                $AdminUrlByHost[$SiteHost] = (Get-SharePointAdminLink -Public $false -tenantFilter $TenantFilter -SiteUrl $GraphSite.webUrl).AdminUrl
                [void]$AdminUrls.Add($AdminUrlByHost[$SiteHost])
            }
            if ($GraphSite.siteCollection.dataLocationCode) { $DataLocationByHost[$SiteHost] = $GraphSite.siteCollection.dataLocationCode }
        }
    }

    $AdminRows = @(foreach ($GeoAdminUrl in $AdminUrls) {
            Get-CIPPSPOAdminListData -TenantFilter $TenantFilter -AdminUrl $GeoAdminUrl -Type SharePoint -RowLimit 5000 -ViewFields @(
                'Title', 'SiteUrl', 'SiteId', 'StorageUsed', 'StorageQuota', 'NumOfFiles', 'TemplateName', 'TimeCreated', 'SiteOwnerName', 'SiteOwnerEmail', 'LastActivityOn', 'ArchiveStatus'
            )
        })

    $RequestId = 0
    $MissingSiteRequests = foreach ($Row in $AdminRows) {
        $RowUrl = ([string]$Row.SiteUrl).TrimEnd('/')
        $RowSiteId = ([string]$Row.SiteId).Trim('{}')
        if ([string]::IsNullOrWhiteSpace($RowUrl) -or $GraphByWebUrl.ContainsKey($RowUrl) -or ($RowSiteId -and $GraphBySiteId.ContainsKey($RowSiteId))) { continue }
        $SiteUri = [System.Uri]$RowUrl
        @{
            id     = [string]$RequestId++
            method = 'GET'
            url    = "sites/$($SiteUri.Host):$($SiteUri.AbsolutePath)?`$select=id,createdDateTime,displayName,webUrl,sharepointIds"
        }
    }
    if (@($MissingSiteRequests).Count -gt 0) {
        foreach ($Response in @(New-GraphBulkRequest -tenantid $TenantFilter -Requests @($MissingSiteRequests) -asapp $true | Where-Object { $_.status -eq 200 })) {
            $GraphBySiteId[([string]$Response.body.sharepointIds.siteId).Trim('{}').ToLowerInvariant()] = $Response.body
            $GraphByWebUrl[$Response.body.webUrl.TrimEnd('/').ToLowerInvariant()] = $Response.body
        }
    }

    $ArchiveByUrl = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($IncludeArchive) {
        try {
            foreach ($SpoSite in @(Get-CIPPSPOSite -TenantFilter $TenantFilter -UseCertificate -Properties 'ArchivedFileDiskUsed', 'AllowFileArchive')) {
                if ([string]::IsNullOrWhiteSpace($SpoSite.Url)) { continue }
                $ArchiveByUrl[$SpoSite.Url.TrimEnd('/').ToLowerInvariant()] = @{
                    archivedFileDiskUsedBytes = $SpoSite.ArchivedFileDiskUsed
                    allowFileArchive          = $SpoSite.AllowFileArchive
                }
            }
        } catch {
            if ($_.Exception.Data['SPOAccessDenied']) {
                Write-LogMessage -API $LogApi -tenant $TenantFilter -message $_.Exception.Message -sev Warning
            } else {
                Write-LogMessage -API $LogApi -tenant $TenantFilter -message "SharePoint file archive enrichment skipped: $($_.Exception.Message)" -sev Warning -LogData (Get-CippException -Exception $_)
            }
        }
    }

    $SiteListing = [System.Collections.Generic.List[object]]::new()
    $UsageRows = [System.Collections.Generic.List[object]]::new()

    foreach ($Row in $AdminRows) {
        if ($null -eq $Row) { continue }

        $RowUrl = [string]$Row.SiteUrl
        $RowTitle = [string]$Row.Title
        $RowSiteId = ([string]$Row.SiteId).Trim('{}')
        if ([string]::IsNullOrWhiteSpace($RowSiteId) -and [string]::IsNullOrWhiteSpace($RowUrl)) { continue }

        $GraphSite = $null
        if (-not [string]::IsNullOrWhiteSpace($RowSiteId)) {
            $GraphSite = $GraphBySiteId[$RowSiteId.ToLowerInvariant()]
        }
        if (-not $GraphSite -and $RowUrl) {
            $GraphSite = $GraphByWebUrl[$RowUrl.TrimEnd('/').ToLowerInvariant()]
        }

        $SiteGuid = if ($GraphSite -and $GraphSite.sharepointIds.siteId) { [string]$GraphSite.sharepointIds.siteId } else { $RowSiteId }
        $SiteGuid = $SiteGuid.Trim('{}')
        if ([string]::IsNullOrWhiteSpace($SiteGuid)) { continue }

        $OwnerEmail = [string]$Row.SiteOwnerEmail
        $OwnerName = [string]$Row.SiteOwnerName
        if ([string]::IsNullOrWhiteSpace($OwnerName)) { $OwnerName = $OwnerEmail }

        $ListingItem = [PSCustomObject]@{
            id              = $(if ($GraphSite -and $GraphSite.id) { $GraphSite.id } else { $SiteGuid })
            sharepointIds   = [PSCustomObject]@{
                siteId = $SiteGuid
                webId  = $(if ($GraphSite -and $GraphSite.sharepointIds.webId) { $GraphSite.sharepointIds.webId } else { $null })
            }
            createdDateTime = $(if ($Row.TimeCreated) { $Row.TimeCreated } elseif ($GraphSite) { $GraphSite.createdDateTime } else { $null })
            displayName     = $(if ($RowTitle) { $RowTitle } elseif ($GraphSite) { $GraphSite.displayName } else { $SiteGuid })
            webUrl          = $(if ($RowUrl) { $RowUrl } elseif ($GraphSite) { $GraphSite.webUrl } else { $null })
            isPersonalSite  = $false
            archiveStatus   = switch ([string]$Row.ArchiveStatus) {
                '' { 'active' }
                'NotArchived' { 'active' }
                'RecentlyArchived' { 'archived' }
                'FullyArchived' { 'archived' }
                'Reactivating' { 'reactivating' }
                default { 'unknown' }
            }
            dataLocation    =$(if ($RowUrl -and $DataLocationByHost.Count -gt 0) { $DataLocationByHost[([uri]$RowUrl).Host] } else { $null })
            AutoMapUrl      = ''
        }

        if ($IncludeArchive -and -not [string]::IsNullOrWhiteSpace($ListingItem.webUrl)) {
            $ArchiveFields = $null
            if ($ArchiveByUrl.TryGetValue($ListingItem.webUrl.TrimEnd('/').ToLowerInvariant(), [ref]$ArchiveFields)) {
                $ListingItem | Add-Member -NotePropertyMembers ([ordered]@{
                        archivedFileDiskUsedBytes = $ArchiveFields.archivedFileDiskUsedBytes
                        allowFileArchive          = $ArchiveFields.allowFileArchive
                    }) -Force
            }
        }

        [void]$SiteListing.Add($ListingItem)

        $UsageRows.Add([PSCustomObject]@{
                id                      = $SiteGuid
                siteId                  = $SiteGuid
                ownerDisplayName        = $OwnerName
                ownerPrincipalName      = $OwnerEmail
                lastActivityDate        = $Row.LastActivityOn
                fileCount               = $Row.NumOfFiles
                storageUsedInBytes      = $Row.StorageUsed
                storageAllocatedInBytes = $Row.StorageQuotaBytes
                rootWebTemplate         = ConvertTo-SPOUsageRootWebTemplate -TemplateName ([string]$Row.TemplateName)
                reportRefreshDate       = $ReportRefreshDate
            })
    }

    $RequestId = 0
    $ListRequests = foreach ($Site in $SiteListing) {
        if (-not $Site.sharepointIds.siteId) { continue }
        @{
            id     = $RequestId++
            method = 'GET'
            url    = "sites/$($Site.sharepointIds.siteId)/lists?`$select=id,list,parentReference"
        }
    }

    $ListIdBySiteKey = @{}
    if (@($ListRequests).Count -gt 0) {
        try {
            foreach ($List in @((New-GraphBulkRequest -tenantid $TenantFilter -scope 'https://graph.microsoft.com/.default' -Requests @($ListRequests) -asapp $true).body.value)) {
                if ($List.list.template -ne 'DocumentLibrary') { continue }
                $ParentSiteId = $List.parentReference.siteId
                if (-not $ParentSiteId) { continue }
                foreach ($Key in ([string]$ParentSiteId -split ',')) {
                    if ($Key -and -not $ListIdBySiteKey.ContainsKey($Key)) { $ListIdBySiteKey[$Key] = $List.id }
                }
            }
        } catch {
            Write-LogMessage -Message "Error getting auto map urls for SharePoint site usage: $($_.Exception.Message)" -Sev 'Error' -tenant $TenantFilter -API $LogApi -LogData (Get-CippException -Exception $_)
        }
    }

    foreach ($Site in $SiteListing) {
        $SiteKey = [string]$Site.sharepointIds.siteId
        $ListId = if ($SiteKey) { $ListIdBySiteKey[$SiteKey] } else { $null }
        if (-not $ListId) { continue }
        $Site.AutoMapUrl = "tenantId=$($TenantId)&webId={$($Site.sharepointIds.webId)}&siteid={$($Site.sharepointIds.siteId)}&webUrl=$($Site.webUrl)&listId={$ListId}"
    }

    return [PSCustomObject]@{
        SiteListing = $SiteListing
        UsageRows   = $UsageRows
    }
}
