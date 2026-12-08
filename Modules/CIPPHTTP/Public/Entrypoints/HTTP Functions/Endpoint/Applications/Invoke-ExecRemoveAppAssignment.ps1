function Invoke-ExecRemoveAppAssignment {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Endpoint.Application.ReadWrite
    .DESCRIPTION
        Removes one assignment from an Intune app and keeps the rest, or removes all of them with RemoveAll.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Body.tenantFilter
    # Intune app id.
    $AppId = $Request.Body.ID
    # Id of the assignment to remove.
    $AssignmentId = $Request.Body.AssignmentId
    # Remove every assignment from the app.
    # Only a real true counts: [bool]'false' is $true in PowerShell.
    $RemoveAll = $Request.Body.RemoveAll -eq $true

    if (-not $AppId -or (-not $AssignmentId -and -not $RemoveAll)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'ID and AssignmentId (or RemoveAll) are required' } })
    }

    try {
        if ($RemoveAll) {
            # Policy set assignments are managed on the policy set; refuse instead of reporting a partial removal as complete.
            $Existing = @(New-GraphGetRequest -uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$AppId/assignments" -tenantid $TenantFilter)
            if ($Existing | Where-Object { $_.source -eq 'policySets' }) {
                $Result = "App $AppId is assigned through a policy set. Remove it from the policy set first, then remove its other assignments."
                return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Conflict; Body = @{ Results = $Result } })
            }
            $Body = ConvertTo-Json -InputObject @{ mobileAppAssignments = @() } -Compress -Depth 10
            $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$AppId/assign" -tenantid $TenantFilter -type POST -body $Body
            $Result = "Removed all assignments from app $AppId"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev 'Info'
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::OK; Body = @{ Results = $Result } })
        }
        $Existing = @(New-GraphGetRequest -uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$AppId/assignments" -tenantid $TenantFilter)
        $Removed = $null
        $Kept = [System.Collections.Generic.List[object]]::new()
        foreach ($Assignment in $Existing) {
            if ($Assignment.id -eq $AssignmentId) { $Removed = $Assignment; continue }
            $Entry = @{
                '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                target        = $Assignment.target
                intent        = $Assignment.intent
            }
            # Graph rejects settings on exclusion targets.
            if ($Assignment.target.'@odata.type' -ne '#microsoft.graph.exclusionGroupAssignmentTarget' -and $null -ne $Assignment.settings) {
                $Entry.settings = $Assignment.settings
            }
            $Kept.Add($Entry)
        }
        if (-not $Removed) {
            throw [System.Management.Automation.ItemNotFoundException]::new("Assignment $AssignmentId was not found on app $AppId. It may already have been removed.")
        }

        $Body = ConvertTo-Json -InputObject @{ mobileAppAssignments = @($Kept) } -Compress -Depth 10
        $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$AppId/assign" -tenantid $TenantFilter -type POST -body $Body
        $Result = "Removed the assignment from app $AppId"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Target = if ($RemoveAll) { 'all assignments' } else { 'the assignment' }
        $Result = "Failed to remove $Target from app $AppId. Error: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
