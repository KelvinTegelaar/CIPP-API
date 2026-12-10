Function Invoke-RemoveApp {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Endpoint.Application.ReadWrite
    .SYNOPSIS
        Deletes an Intune application from a tenant.
    .DESCRIPTION
        Deletes a mobileApp in Intune. When RemoveRelationships is true, clears outgoing supersedence and
        dependency links on the app and removes incoming references to it from any parent apps first so
        Intune allows deletion.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    # Intune mobileApp GUID to delete
    $policyId = $Request.Query.ID ?? $Request.Body.ID
    # Remove supersedence and dependency links involving this app before deleting it
    $RemoveRelationships = ($Request.Body.RemoveRelationships -eq $true) -or ($Request.Query.RemoveRelationships -eq $true)

    if ([string]::IsNullOrWhiteSpace($policyId)) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'ID is required' }
            })
    }

    try {
        $BaseUri = 'https://graph.microsoft.com/beta/deviceAppManagement/mobileApps'
        if ($RemoveRelationships) {
            $Relationships = @()
            try {
                $Relationships = @(New-GraphGetRequest -uri "$BaseUri/$policyId/relationships" -tenantid $TenantFilter)
            } catch {
                Write-LogMessage -Headers $Headers -API $APIName -message "Could not read relationships for app $policyId before delete: $($_.Exception.Message)" -Sev Warning -tenant $TenantFilter
            }

            # Graph lists every link from the app's own side: sourceId is this app and targetType says whether the
            # other app is its parent or its child. Roles come from targetId and targetType together.
            $HasOutgoing = $false
            $ParentIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($Rel in $Relationships) {
                if (-not $Rel -or (-not $Rel.sourceId -and -not $Rel.targetId)) { continue }
                $ThisIsTarget = $Rel.targetId -eq $policyId
                $TargetIsParent = $Rel.targetType -eq 'parent'
                $ThisIsChild = if ($ThisIsTarget) { -not $TargetIsParent } else { $TargetIsParent }
                if (-not $ThisIsChild) { $HasOutgoing = $true; continue }
                $ParentId = if ($ThisIsTarget) { [string]$Rel.sourceId } else { [string]$Rel.targetId }
                if ($ParentId) { [void]$ParentIds.Add($ParentId) }
            }

            if ($HasOutgoing) {
                $null = New-GraphPostRequest -uri "$BaseUri/$policyId/updateRelationships" -type POST -Body '{"relationships":[]}' -tenant $TenantFilter
            }

            # updateRelationships replaces the parent's own child links, so every other child link it has is sent back
            foreach ($ParentId in $ParentIds) {
                $ParentRelationships = @(New-GraphGetRequest -uri "$BaseUri/$ParentId/relationships" -tenantid $TenantFilter)
                $Kept = [System.Collections.Generic.List[hashtable]]::new()
                foreach ($ParentRel in $ParentRelationships) {
                    if (-not $ParentRel) { continue }
                    $ParentIsTarget = $ParentRel.targetId -eq $ParentId
                    $TargetIsParent = $ParentRel.targetType -eq 'parent'
                    $ParentIsChild = if ($ParentIsTarget) { -not $TargetIsParent } else { $TargetIsParent }
                    $ChildId = if ($ParentIsTarget) { [string]$ParentRel.sourceId } else { [string]$ParentRel.targetId }
                    if ($ParentIsChild -or -not $ChildId -or $ChildId -eq $policyId) { continue }
                    if ($ParentRel.'@odata.type' -eq '#microsoft.graph.mobileAppSupersedence') {
                        $Kept.Add(@{
                                '@odata.type'    = '#microsoft.graph.mobileAppSupersedence'
                                targetId         = $ChildId
                                supersedenceType = [string]$ParentRel.supersedenceType
                            })
                    } elseif ($ParentRel.'@odata.type' -eq '#microsoft.graph.mobileAppDependency') {
                        $Kept.Add(@{
                                '@odata.type'  = '#microsoft.graph.mobileAppDependency'
                                targetId       = $ChildId
                                dependencyType = [string]$ParentRel.dependencyType
                            })
                    }
                }
                $Body = ConvertTo-Json -InputObject @{ relationships = @($Kept.ToArray()) } -Depth 5 -Compress
                $null = New-GraphPostRequest -uri "$BaseUri/$ParentId/updateRelationships" -type POST -Body $Body -tenant $TenantFilter
            }
        }

        $null = New-GraphPostRequest -uri "$BaseUri/$policyId" -type DELETE -tenant $TenantFilter
        $Result = "Successfully deleted app with $policyId"
        Write-LogMessage -Headers $Headers -API $APIName -message $Result -Sev Info -tenant $TenantFilter
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to delete app with $policyId. Error: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -message $Result -Sev Error -tenant $TenantFilter -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{'Results' = "$Result" }
        })
}
