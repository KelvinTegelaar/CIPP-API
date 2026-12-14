function Invoke-ListApiTest {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Core.Read
    .DESCRIPTION
        Returns the tenant scope applied to the current API request. Used to check that the API answers and which tenants the caller is limited to.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Response = @{}
    # Has to come from CIPPCore. These slots are module scoped, so reading $script:Cipp*Storage
    # from here would return CIPPHTTP's own - always empty - variables and report that no tenant
    # scoping is applied regardless of what is actually in force.
    $RequestContext = Get-CippRequestContext
    $Response.AllowedTenants = $RequestContext.AllowedTenants
    $Response.AllowedGroups = $RequestContext.AllowedGroups
    $Response.RequestContext = $RequestContext

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = $Response
        })
}
