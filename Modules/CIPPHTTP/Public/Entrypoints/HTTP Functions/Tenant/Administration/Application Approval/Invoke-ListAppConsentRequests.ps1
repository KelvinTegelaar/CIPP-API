function Invoke-ListAppConsentRequests {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Administration.Read
    .DESCRIPTION
        Lists pending application consent requests in a tenant, filterable by request status.
    #>
    param($Request, $TriggerMetadata)
    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter
    $RequestStatus = $Request.Query.RequestStatus
    $Filter = $Request.Query.Filter

    try {
        if ($TenantFilter -eq 'AllTenants') {
            throw 'AllTenants is not yet supported'
        }

        # Apply server-side filtering if requested
        $Uri = 'https://graph.microsoft.com/beta/identityGovernance/appConsent/appConsentRequests' # Need the beta endpoint to get consentType
        if ($Filter -eq $true -and $RequestStatus) {
            switch ($RequestStatus) {
                'InProgress' {
                    $FilterQuery = "userConsentRequests/any (u:u/status eq '$RequestStatus')"
                    $Uri = "$Uri`?`$filter=$([System.Web.HttpUtility]::UrlEncode($FilterQuery))"
                    Write-Information "Applying server-side filter for RequestStatus: $RequestStatus"
                    $ServerSideFilteringApplied = $true
                }
                default {
                    # All the other values are not supported yet even if the Graph API docs say they are. -Bobby
                    $ServerSideFilteringApplied = $false
                }
            }
        }

        $appConsentRequests = New-GraphGetRequest -Uri $Uri -tenantid $TenantFilter

        # Every app's user requests in one $batch rather than a call per app
        $UserRequestsByApp = @{}
        if ($appConsentRequests) {
            $BulkRequests = foreach ($app in $appConsentRequests) {
                @{ id = [string]$app.id; method = 'GET'; url = "identityGovernance/appConsent/appConsentRequests/$($app.id)/userConsentRequests" }
            }
            foreach ($Response in (New-GraphBulkRequest -tenantid $TenantFilter -Requests @($BulkRequests) -Version 'v1.0')) {
                if ($Response.status -ge 400) {
                    throw ($Response.body.error.message ?? "Listing the user requests for consent request $($Response.id) failed with $($Response.status)")
                }
                $UserRequestsByApp[[string]$Response.id] = $Response.body.value
            }
        }

        $Results = foreach ($app in $appConsentRequests) {
            $UserRequestsByApp[[string]$app.id] | ForEach-Object {
                [pscustomobject]@{
                    appId                 = $app.appId
                    appDisplayName        = $app.appDisplayName
                    requestUser           = $_.createdBy.user.userPrincipalName
                    requestReason         = $_.reason
                    requestDate           = $_.createdDateTime
                    requestStatus         = $_.status
                    reviewedBy            = $_.approval.stages.reviewedBy.userPrincipalName
                    reviewedJustification = $_.approval.stages.justification
                    reviewedDate          = $_.approval.stages.reviewedDateTime
                    reviewedStatus        = $_.approval.stages.status
                    scopes                = $app.pendingScopes.displayName
                    consentUrl            = if ($app.consentType -eq 'Static') {
                        # if something is going wrong here you've probably stumbled on a fourth variation - rvdwegen
                        "https://login.microsoftonline.com/$($TenantFilter)/adminConsent?client_id=$($app.appId)&bf_id=$($app.id)&redirect_uri=https://entra.microsoft.com/TokenAuthorize"
                    } elseif ($app.pendingScopes.displayName) {
                        "https://login.microsoftonline.com/$($TenantFilter)/v2.0/adminConsent?client_id=$($app.appId)&scope=$($app.pendingScopes.displayName -Join(' '))&bf_id=$($app.id)&redirect_uri=https://entra.microsoft.com/TokenAuthorize"
                    } else {
                        "https://login.microsoftonline.com/$($TenantFilter)/adminConsent?client_id=$($app.appId)&bf_id=$($app.id)&redirect_uri=https://entra.microsoft.com/TokenAuthorize"
                    }
                }
            }
        }

        # Apply filtering if requested. Has to be done before and after the foreach loop, as the serverside filter is only supported for InProgress.
        if ($Filter -eq $true -and $ServerSideFilteringApplied -eq $false) {
            if ($RequestStatus) {
                Write-Information "Filtering by RequestStatus: $RequestStatus"
                $Results = $Results | Where-Object { $_.requestStatus -eq $RequestStatus }
            }
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $StatusCode = [HttpStatusCode]::InternalServerError
        $Results = "Error: $($ErrorMessage.NormalizedError)"
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($Results)
        })
}
