function Get-CIPPIntegratedApps {
    <#
    .SYNOPSIS
        Reads Integrated apps (Microsoft 365 admin center) for a tenant as flat rows.
    .DESCRIPTION
        deployed: every deployed app. blocked: every blocked store app (all pages).
        available: one page of the store catalog, optionally filtered by Query; pass NextLink back to read the next page.
        Returns @{ Apps = rows; NextLink = <next page token or $null> }.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TenantFilter,
        [ValidateSet('deployed', 'available', 'blocked')][string]$Type = 'deployed',
        [string]$Query,
        [string]$NextLink
    )

    $Base = 'https://admin.microsoft.com/fd/addins/api'
    $Scope = 'https://admin.microsoft.com/.default'

    $Raw = switch ($Type) {
        'deployed' {
            (New-GraphGetRequest -uri "$Base/apps?workloads=AzureActiveDirectory,WXPO,MetaOS,SharePoint" -tenantid $TenantFilter -scope $Scope -NoPagination $true).apps
        }
        'blocked' {
            $Token = $null
            do {
                $PageUri = "$Base/availableApps?workloads=MetaOS&pagingMode=true&availability=Blocked&sortBy=Name&sortOrder=Asc"
                if ($Token) { $PageUri = "$PageUri&nextToken=$([uri]::EscapeDataString($Token))" }
                $Page = New-GraphGetRequest -uri $PageUri -tenantid $TenantFilter -scope $Scope -NoPagination $true
                $Page.apps
                # A repeated token would loop forever.
                $Token = if ($Page.nextLink -and $Page.nextLink -ne $Token) { $Page.nextLink } else { $null }
            } while ($Token)
        }
        'available' {
            $PageUri = "$Base/availableApps?workloads=MetaOS&pagingMode=true&sortBy=Name&sortOrder=Asc"
            if ($Query) { $PageUri = "$PageUri&query=$([uri]::EscapeDataString($Query))&availability=Unblocked" }
            if ($NextLink) { $PageUri = "$PageUri&nextToken=$([uri]::EscapeDataString($NextLink))" }
            $Page = New-GraphGetRequest -uri $PageUri -tenantid $TenantFilter -scope $Scope -NoPagination $true
            $Page.apps
        }
    }

    $Apps = foreach ($App in $Raw) {
        if (-not $App) { continue }
        # XML Outlook add-ins (workload WXPO) have no titleId; Microsoft identifies them by the manifest id.
        $TitleId = if ("$($App.workload)" -eq 'WXPO') { "wxpo:$($App.productId)" } else { $App.titleId }
        [PSCustomObject]@{
            id                     = $TitleId
            titleId                = $TitleId
            title                  = $App.title
            shortDescription       = $App.shortDescription
            appType                = $App.appType
            developerName          = $App.developerName
            hostProducts           = @($App.officeProducts) -join ', '
            officeProducts         = @($App.officeProducts)
            currentVersion         = $App.currentVersion
            assetId                = $App.assetId
            activeDirectoryAppId   = $App.activeDirectoryAppId
            manifestId             = $App.sourceIds.manifestId
            deploymentStatus       = $App.deploymentStatus
            isDeployed             = $App.isDeployed
            userAssignmentCategory = $App.userAssignmentCategory
            assignedUsersAndGroups = $App.assignedUsersAndGroups
            appBlockStatus         = $App.appBlockStatus
            # Comes with the Microsoft 365 licence (Planner, Bookings): who has it can't be changed.
            preAcquiredByLicense   = [bool]$App.preAcquiredByLicense
            allowedUsersCategory   = $App.allowedUsersCategory
            allowedUsersAndGroups  = $App.allowedUsersAndGroups
            # Custom app icons are large data URLs; only store icons are links worth sending.
            iconUrl                = if ("$($App.iconUrl)".StartsWith('https://')) { $App.iconUrl } else { $null }
            lastModified           = $App.lastModified
            publishedStatus        = $App.publishedStatus
        }
    }

    [PSCustomObject]@{
        Apps     = @($Apps)
        NextLink = if ($Type -eq 'available' -and $Page.nextLink) { $Page.nextLink } else { $null }
    }
}
