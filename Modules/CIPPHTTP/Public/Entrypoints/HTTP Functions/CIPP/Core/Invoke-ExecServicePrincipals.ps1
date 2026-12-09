function Invoke-ExecServicePrincipals {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.Application.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $env:TenantID

    $Success = $true
    $StatusCode = [HttpStatusCode]::OK

    $Action = $Request.Query.Action ?? 'Default'

    # These values are placed in the Graph URL, so only a GUID or a plain field list is accepted.
    $Invalid = if ($Request.Query.AppId -and -not (Test-IsGuid -String $Request.Query.AppId)) { 'AppId' }
    elseif ($Request.Query.Id -and -not (Test-IsGuid -String $Request.Query.Id)) { 'Id' }
    elseif ($Request.Query.Select -and $Request.Query.Select -notmatch '^[A-Za-z0-9_,.]+\z') { 'Select' }
    if ($Invalid) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = "Invalid $Invalid"; Metadata = @{ Action = $Action; Success = $false } } | ConvertTo-Json -Compress
            })
    }

    try {
        switch ($Request.Query.Action) {
            'Create' {
                $BlockList = @(
                    'e9a7fea1-1cc0-4cd9-a31b-9137ca5deedd', # eM Client
                    'ff8d92dc-3d82-41d6-bcbd-b9174d163620', # PerfectData Software
                    'a245e8c0-b53c-4b67-9b45-751d1dff8e6b', # Newsletter Software Supermailer
                    'b15665d9-eda6-4092-8539-0eec376afd59', # rclone
                    'a43e5392-f48b-46a4-a0f1-098b5eeb4757', # CloudSponge
                    'caffae8c-0882-4c81-9a27-d1803af53a40'  # SigParser
                )
                $Action = 'Create'

                if (@(Test-CIPPAccess -Request $Request -TenantList) -notcontains 'AllTenants') {
                    $Results = 'Creating a service principal in the partner tenant requires access to all tenants.'
                    $Success = $false
                    $StatusCode = [HttpStatusCode]::Forbidden
                } elseif ($Request.Query.AppId -match '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$') {

                    if ($BlockList -contains $Request.Query.AppId) {
                        $Results = 'Service Principal creation is blocked for this AppId'
                        $Success = $false
                        $StatusCode = [HttpStatusCode]::BadRequest
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Results -Sev 'Error'
                    } else {
                        $Body = @{
                            'appId' = $Request.Query.AppId
                        } | ConvertTo-Json -Compress
                        try {
                            $ServicePrincipal = New-GraphPostRequest -Uri 'https://graph.microsoft.com/beta/servicePrincipals' -tenantid $TenantFilter -type POST -body $Body -NoAuthCheck $true
                            $Results = "Created service principal for $($ServicePrincipal.displayName) ($($ServicePrincipal.appId))"
                            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Results -Sev 'Info'
                        } catch {
                            $ErrorMessage = Get-CippException -Exception $_
                            $Results = "Unable to create service principal: $($ErrorMessage.NormalizedError)"
                            $Success = $false
                            $StatusCode = [HttpStatusCode]::InternalServerError
                            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Results -Sev 'Error' -LogData $ErrorMessage
                        }
                    }
                } else {
                    $Results = 'Invalid AppId'
                    $Success = $false
                    $StatusCode = [HttpStatusCode]::BadRequest
                    Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Results -Sev 'Error'
                }
            }
            default {
                if ($Request.Query.AppId) {
                    $Action = 'Get'
                    $Results = New-GraphGetRequest -Uri "https://graph.microsoft.com/beta/servicePrincipals(appId='$([guid]$Request.Query.AppId)')" -tenantid $TenantFilter -NoAuthCheck $true
                } elseif ($Request.Query.Id) {
                    $Action = 'Get'
                    $Results = New-GraphGetRequest -Uri "https://graph.microsoft.com/beta/servicePrincipals/$([guid]$Request.Query.Id)" -tenantid $TenantFilter -NoAuthCheck $true
                } else {
                    $Action = 'List'
                    $Uri = 'https://graph.microsoft.com/beta/servicePrincipals?$top=999&$orderby=displayName&$count=true'
                    if ($Request.Query.Select) {
                        $Uri = '{0}&$select={1}' -f $Uri, $Request.Query.Select
                    }

                    $Results = New-GraphGetRequest -Uri $Uri -ComplexFilter -tenantid $TenantFilter -NoAuthCheck $true
                }
            }
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Results = $ErrorMessage.NormalizedError
        $Success = $false
        $StatusCode = [HttpStatusCode]::InternalServerError
        if ($Action -eq 'Create') {
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Failed to create service principal: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
        }
    }

    $Metadata = @{
        'Action'  = $Action
        'Success' = $Success
    }

    if ($ServicePrincipal) {
        $Metadata.ServicePrincipal = $ServicePrincipal
    }

    if ($Request.Query.AppId) {
        $Metadata.AppId = $Request.Query.AppId
    }

    $Body = @{
        'Results'  = $Results
        'Metadata' = $Metadata
    }

    $Json = $Body | ConvertTo-Json -Depth 10 -Compress
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Json
        })
}
