function Resolve-CIPPSharePointRestContext {
    <#
    .SYNOPSIS
    Resolve the SharePoint REST context for a site-scoped API call

    .DESCRIPTION
    Builds the certificate-authenticated SharePoint REST plumbing shared by site-scoped
    endpoints: the token scope, odata headers, normalized site URL and the /_api base URI.
    The scope follows the site's own geo host on Multi-Geo tenants.

    .PARAMETER TenantFilter
    The tenant the site belongs to

    .PARAMETER SiteUrl
    The full URL of the site
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,

        [Parameter(Mandatory = $true)]
        [string]$SiteUrl
    )

    $NormalizedSiteUrl = $SiteUrl.TrimEnd('/')
    # Read from the text, decoded once: [uri] folds '..' and turns '\' into '/' before either can be seen.
    if ([uri]::UnescapeDataString($NormalizedSiteUrl) -match '[\\?#]|/(\.\.?|_(api|vti_bin)(?![A-Za-z0-9_-])[^/]*)(/|$)') {
        throw [System.ArgumentException]::new("'$SiteUrl' is not a site URL.")
    }
    $SharePointInfo = Get-SharePointAdminLink -Public $false -tenantFilter $TenantFilter -SiteUrl $NormalizedSiteUrl
    $Scope = "$($SharePointInfo.SharePointUrl)/.default"
    # Fail here rather than at the first request, so callers never build on a foreign site URL.
    Assert-CIPPSharePointHost -Uri $NormalizedSiteUrl -Scope $Scope
    $Headers = @{ Accept = 'application/json;odata=nometadata' }
    $BaseUri = "$NormalizedSiteUrl/_api"

    return [PSCustomObject]@{
        SharePointInfo = $SharePointInfo
        SiteUrl        = $NormalizedSiteUrl
        Scope          = $Scope
        Headers        = $Headers
        BaseUri        = $BaseUri
        WebUri         = "$BaseUri/web"
    }
}
