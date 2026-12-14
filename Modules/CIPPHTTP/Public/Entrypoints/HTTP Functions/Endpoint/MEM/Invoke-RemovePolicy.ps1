function Invoke-RemovePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Endpoint.MEM.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers


    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter ?? $Request.body.tenantFilter
    $PolicyId = $Request.Query.ID ?? $Request.body.ID
    $UrlName = $Request.Query.URLName ?? $Request.body.URLName
    # App protection policy lists expose the singular @odata.type as the URLName, but a Graph
    # DELETE needs the plural collection segment under deviceAppManagement. Normalize here.
    $GraphPath = Get-CIPPIntunePolicyGraphPath -UrlName "$UrlName"

    if (-not $TenantFilter) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ 'Results' = 'tenantFilter is required' } })
    }
    if ("$PolicyId" -cnotmatch '^[A-Za-z0-9_-]+\z') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ 'Results' = 'ID is required and can only contain letters, numbers, hyphens and underscores' } })
    }
    $PolicyPaths = [System.Collections.Generic.HashSet[string]]::new([string[]]@(
            'deviceManagement/deviceConfigurations'
            'deviceManagement/windowsDriverUpdateProfiles'
            'deviceManagement/windowsFeatureUpdateProfiles'
            'deviceManagement/windowsQualityUpdatePolicies'
            'deviceManagement/windowsQualityUpdateProfiles'
            'deviceManagement/hardwareConfigurations'
            'deviceManagement/groupPolicyConfigurations'
            'deviceManagement/configurationPolicies'
            'deviceManagement/deviceCompliancePolicies'
            'deviceManagement/intents'
            'deviceAppManagement/mobileAppConfigurations'
            'deviceAppManagement/managedAppPolicies'
            'deviceAppManagement/androidManagedAppProtections'
            'deviceAppManagement/iosManagedAppProtections'
            'deviceAppManagement/windowsManagedAppProtections'
            'deviceAppManagement/mdmWindowsInformationProtectionPolicies'
            'deviceAppManagement/windowsInformationProtectionPolicies'
            'deviceAppManagement/targetedManagedAppConfigurations'
        ), [System.StringComparer]::OrdinalIgnoreCase)
    if (-not $PolicyPaths.Contains($GraphPath)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ 'Results' = "'$UrlName' is not a supported Intune policy type" } })
    }

    try {
        $null = New-GraphPostRequest -uri "https://graph.microsoft.com/beta/$($GraphPath)('$($PolicyId)')" -type DELETE -tenant $TenantFilter

        $Results = "Successfully deleted the $UrlName policy with ID: $($PolicyId)"
        Write-LogMessage -headers $Headers -API $APINAME -message $Results -Sev Info -tenant $TenantFilter
        $StatusCode = [HttpStatusCode]::OK

    } catch {
        # Multi-admin approval: the request is raised (or already open from an earlier attempt) and CIPP
        # completes the delete once approved
        $ApprovalCode = $_.Exception.Data['IntuneApprovalCode']
        if ($ApprovalCode -or "$($_.Exception.Data['RawErrorBody']) $($_.Exception.Message)" -match 'active Approval Request already exists') {
            $Pending = $ApprovalCode ? $_.Exception.Message : 'An Intune multi-admin approval request for this deletion is already waiting for another administrator.'
            $Results = [pscustomobject]@{
                resultText = "Policy $($PolicyId) was not deleted yet. $Pending"
                state      = 'warning'
                copyField  = $ApprovalCode ?? $PolicyId
            }
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Accepted
                    Body       = [pscustomobject]@{ Results = $Results }
                })
        }
        $ErrorMessage = Get-CippException -Exception $_
        $Results = "Could not delete policy: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APINAME -message $Results -Sev Error -tenant $TenantFilter -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    $Body = [pscustomobject]@{'Results' = "$Results" }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })


}
