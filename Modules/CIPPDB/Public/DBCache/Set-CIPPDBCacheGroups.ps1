function Set-CIPPDBCacheGroups {
    <#
    .SYNOPSIS
        Caches all groups for a tenant

    .PARAMETER TenantFilter
        The tenant to cache groups for

    .PARAMETER QueueId
        The queue ID to update with total tasks (optional)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [string]$QueueId
    )

    try {
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message 'Caching groups' -sev Debug

        $MemberBatchSize = 50
        $GroupSelect = 'id,createdDateTime,displayName,description,mail,mailEnabled,mailNickname,resourceProvisioningOptions,securityEnabled,visibility,organizationId,onPremisesSamAccountName,membershipRule,groupTypes,onPremisesSyncEnabled,assignedLicenses,licenseProcessingState,membershipRuleProcessingState,isAssignableToRole,isHardDeleteProtectionEnabled'
        $GroupUri = "https://graph.microsoft.com/beta/groups?`$top=999&`$select=$GroupSelect&`$expand=owners(`$select=id,displayName,userPrincipalName)"

        # Stream groups in batches of $MemberBatchSize so peak memory is one batch of rows
        # plus their member lists, not the whole tenant. The writer is opened before the
        # pipeline on purpose: GetSteppablePipeline() captures whichever scope is live, so
        # opening it inside ForEach-Object captures the Graph call's scope, which is gone
        # by End() - the end block then fails with "is not recognized".
        $CachedCount = 0
        $PendingBatch = [System.Collections.Generic.List[object]]::new()
        $Writer = { Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'Groups' -AddCount }.GetSteppablePipeline()
        $Writer.Begin($true)

        function Write-GroupBatch {
            param(
                [System.Collections.Generic.List[object]]$Batch,
                $PipelineWriter,
                [ref]$Count
            )

            if ($Batch.Count -eq 0) { return }

            $MemberRequests = $Batch | ForEach-Object {
                if ($_.id -and $_.groupTypes -notcontains 'DynamicMembership') {
                    [PSCustomObject]@{
                        id     = $_.id
                        method = 'GET'
                        url    = "/groups/$($_.id)/members?`$top=999&`$select=id,displayName,userPrincipalName"
                    }
                }
            }

            $MembersByGroupId = @{}
            if ($MemberRequests) {
                Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Fetching group members for batch of $($Batch.Count)" -sev Debug
                # A batch of 50 groups is three $batch calls; sent together they take a third of the time
                $MemberResults = New-GraphBulkRequest -Requests @($MemberRequests) -tenantid $TenantFilter -MaxConcurrency 3
                foreach ($Result in $MemberResults) {
                    if ($Result.id) { $MembersByGroupId[$Result.id] = $Result.body.value }
                }
                $MemberResults = $null
            }

            foreach ($Group in $Batch) {
                $groupType = if ($Group.groupTypes -contains 'Unified') { 'Microsoft 365' }
                elseif ($Group.mailEnabled -and $Group.securityEnabled) { 'Mail-Enabled Security' }
                elseif (-not $Group.mailEnabled -and $Group.securityEnabled) { 'Security' }
                elseif ([string]::IsNullOrEmpty($Group.groupTypes) -and $Group.mailEnabled -and -not $Group.securityEnabled) { 'Distribution List' }
                else { 'Unknown' }
                $calculatedGroupType = if ($Group.groupTypes -contains 'Unified') { 'm365' }
                elseif ($Group.mailEnabled -and $Group.securityEnabled) { 'security' }
                elseif (-not $Group.mailEnabled -and $Group.securityEnabled) { 'generic' }
                elseif ([string]::IsNullOrEmpty($Group.groupTypes) -and $Group.mailEnabled -and -not $Group.securityEnabled) { 'distributionList' }
                else { 'unknown' }

                $NoteProperties = [ordered]@{}
                if ($Group.id -and $Group.groupTypes -notcontains 'DynamicMembership') {
                    $NoteProperties['members'] = $MembersByGroupId[$Group.id]
                    # Precompute the UPN CSV so the paged list read can stream the stored blob
                    # verbatim instead of parsing every member array (heavy on 50k-member groups).
                    $NoteProperties['membersCsv'] = ($MembersByGroupId[$Group.id].userPrincipalName -join ',')
                }
                if ($Group.owners) {
                    $NoteProperties['ownersCsv'] = ($Group.owners.userPrincipalName -join ',')
                }
                # Set unconditionally (unlike ownersCsv above) so a genuinely owner-less group
                # still gets an explicit false baked into the blob - the AsRawJson paged read
                # streams this stored blob verbatim and never recomputes it.
                $NoteProperties['hasOwner'] = [bool]($Group.owners -and $Group.owners.Count -gt 0)
                $NoteProperties['primDomain'] = ($Group.mail -split '@' | Select-Object -Last 1)
                $NoteProperties['teamsEnabled'] = ($Group.resourceProvisioningOptions -contains 'Team')
                $NoteProperties['dynamicGroupBool'] = ($Group.groupTypes -contains 'DynamicMembership')
                $NoteProperties['groupType'] = $groupType
                $NoteProperties['calculatedGroupType'] = $calculatedGroupType

                # Same as Add-Member -Force without its pipeline: half the allocation per row
                $Props = $Group.PSObject.Properties
                foreach ($Name in $NoteProperties.Keys) { $Props.Remove($Name); $Props.Add([psnoteproperty]::new($Name, $NoteProperties[$Name])) }
                $Count.Value++
                $PipelineWriter.Process($Group)
            }

            $Batch.Clear()
            $MembersByGroupId = $null
        }

        try {
            # -ErrorAction Stop: an unauthorised tenant only writes an error and returns nothing,
            # which would otherwise be recorded below as a tenant with no groups.
            New-GraphGetRequest -uri $GroupUri -tenantid $TenantFilter -Stream -ErrorAction Stop | ForEach-Object {
                $PendingBatch.Add($_)
                if ($PendingBatch.Count -ge $MemberBatchSize) {
                    Write-GroupBatch -Batch $PendingBatch -PipelineWriter $Writer -Count ([ref]$CachedCount)
                }
            }

            Write-GroupBatch -Batch $PendingBatch -PipelineWriter $Writer -Count ([ref]$CachedCount)

            # Ended on an empty result too: the count row is what tells a tenant with no groups
            # apart from one that was never collected. Existing rows are only replaced when rows were written.
            $Writer.End()
            Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Cached $CachedCount groups with members and owners successfully" -sev Debug
        } finally {
            $Writer.Dispose()
        }

    } catch {
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter `
            -message "Failed to cache groups: $($_.Exception.Message)" -sev Error
    }
}
