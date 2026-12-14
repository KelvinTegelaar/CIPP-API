function Invoke-ListDirectoryObjects {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Core.Read
    .DESCRIPTION
        Resolves Entra ID directory objects by their IDs using the directoryObjects/getByIds batch endpoint. Accepts an array of object IDs in the request body.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Body.partnerLookup ? $env:TenantID : $Request.Body.tenantFilter
    $AsApp = $Request.Body.partnerLookup ? $false : $Request.Body.asApp
    $Select = $Request.Body.partnerLookup ? 'id,displayName,userPrincipalName,mail' : $Request.Body.'$select'
    $Ids = $Request.Body.ids

    # AnyTenant: enforce tenant scope here; Get-Tenants is narrowed to the caller's allowed tenants
    if (-not $Request.Body.partnerLookup) {
        $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
        if ($AllowedTenants -notcontains 'AllTenants' -and -not (Get-Tenants -TenantFilter $TenantFilter)) {
            return ([HttpResponseContext]@{
                    StatusCode = [System.Net.HttpStatusCode]::Forbidden
                    Body       = 'Access to this tenant is not allowed'
                })
        }
    }

    $BaseUri = 'https://graph.microsoft.com/beta/directoryObjects/getByIds'
    if ($Select) {
        $Uri = '{0}?$select={1}' -f $BaseUri, $Select
    } else {
        $Uri = $BaseUri
    }

    $Body = @{
        ids = $Ids
    } | ConvertTo-Json -Depth 10

    try {
        $Results = New-GraphPOSTRequest -tenantid $TenantFilter -uri $Uri -body $Body -AsApp $AsApp -NoAuthCheck $true
        $StatusCode = [System.Net.HttpStatusCode]::OK
    } catch {
        $StatusCode = [System.Net.HttpStatusCode]::InternalServerError
        $Results = $_.Exception.Message
        Write-Warning "Error retrieving directory objects: $Results"
        Write-Information $_.InvocationInfo.PositionMessage
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Results
        })
}
