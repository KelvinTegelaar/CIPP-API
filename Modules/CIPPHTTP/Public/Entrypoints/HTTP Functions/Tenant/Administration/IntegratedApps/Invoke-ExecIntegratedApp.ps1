function Invoke-ExecIntegratedApp {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.IntegratedApps.ReadWrite
    .SYNOPSIS
        Deploy, remove, allow, block or unblock an Integrated app
    .DESCRIPTION
        Acts on one Integrated app in a tenant, as the Microsoft 365 admin center's Integrated apps page does: Deploy
        installs it for everyone or chosen users and groups, Undeploy removes it, Allow sets who may install it, Block
        and Unblock change whether anyone can. The app fields come from a ListIntegratedApps row. For an Outlook add-in
        installed through Exchange (exo:<AppId>), Deploy changes who has it (groups go to their members with their own
        mailbox) and Undeploy removes it.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Headers = $Request.Headers
    $APIName = $Request.Params.CIPPEndpoint
    $TenantFilter = $Request.Body.tenantFilter.value ?? $Request.Body.tenantFilter
    $Command = switch ("$($Request.Body.Action.value ?? $Request.Body.Action)") {
        'Deploy' { 'DEPLOY' }
        'Undeploy' { 'UNDEPLOY' }
        'Allow' { 'ALLOW' }
        'Block' { 'BLOCK' }
        'Unblock' { 'UNBLOCK' }
    }
    # Everyone or Specific (users and groups), for Deploy and Allow
    $AssignTo = "$($Request.Body.assignTo.value ?? $Request.Body.assignTo)"
    $Members = @(
        foreach ($User in @($Request.Body.users)) { if ($User) { @{ Id = "$($User.value ?? $User)"; Type = 'User' } } }
        foreach ($Group in @($Request.Body.groups)) { if ($Group) { @{ Id = "$($Group.value ?? $Group)"; Type = 'Group' } } }
    )

    if (-not $TenantFilter) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'tenantFilter is required' } })
    }
    if (-not $Request.Body.titleId) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'titleId is required' } })
    }
    if (-not $Command) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Action must be Deploy, Undeploy, Allow, Block or Unblock' } })
    }
    # exo:<AppId> rows are Outlook add-ins installed through Exchange: Deploy changes who has them, Undeploy removes them.
    $ExoAppId = if ("$($Request.Body.titleId)".StartsWith('exo:')) { "$($Request.Body.titleId)".Substring(4) }
    if ($ExoAppId -and $Command -notin 'DEPLOY', 'UNDEPLOY') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Outlook add-ins installed through Exchange can only be changed to go to different people, or removed.' } })
    }
    # Apps that come with the licence are assigned by it; the admin center can't change them either.
    if ($Request.Body.preAcquiredByLicense -eq $true -and $Command -in 'DEPLOY', 'UNDEPLOY') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = "$($Request.Body.title ?? 'This app') comes with the Microsoft 365 licence, so who has it can't be changed." } })
    }
    if ($Command -in 'DEPLOY', 'ALLOW' -and $AssignTo -ne 'Everyone' -and $Members.Count -eq 0) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose everyone or at least one user or group.' } })
    }

    $App = [PSCustomObject]@{
        titleId              = $Request.Body.titleId
        title                = $Request.Body.title
        assetId              = $Request.Body.assetId
        activeDirectoryAppId = $Request.Body.activeDirectoryAppId
        currentVersion       = $Request.Body.currentVersion
        appType              = $Request.Body.appType
    }

    try {
        $Result = if ($ExoAppId -and $Command -eq 'DEPLOY') {
            # Exchange takes people with their own mailbox, not groups; the add-in keeps its on/off default.
            $Audience = if ($AssignTo -eq 'Everyone') { @{ ProvidedTo = 'Everyone' } } else {
                $GroupIds = @(foreach ($Member in $Members) { if ($Member.Type -eq 'Group') { $Member.Id } })
                $UserIds = @(foreach ($Member in $Members) { if ($Member.Type -eq 'User') { $Member.Id } })
                $UserList = if ($GroupIds.Count -gt 0) {
                    @(Get-CIPPOutlookAddInUserList -Group $GroupIds -UserId $UserIds -Groups @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'Groups' -Fields 'id', 'displayName', 'members') -Mailboxes @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'Mailboxes' -Fields 'ExternalDirectoryObjectId', 'recipientTypeDetails'))
                } else { $UserIds }
                @{ ProvidedTo = 'SpecificUsers'; UserList = @($UserList) }
            }
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-App' -cmdParams (@{ OrganizationApp = $true; Identity = $ExoAppId } + $Audience)
            $Who = if ($AssignTo -eq 'Everyone') { 'everyone' } else { "$(@($Audience.UserList).Count) people" }
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Changed Outlook add-in $($App.title ?? $ExoAppId) to go to $Who" -Sev 'Info'
            "$($App.title ?? $ExoAppId) now goes to $Who."
        } elseif ($ExoAppId) {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Remove-App' -cmdParams @{ OrganizationApp = $true; Identity = $ExoAppId; Confirm = $false }
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Removed Outlook add-in $($App.title ?? $ExoAppId)" -Sev 'Info'
            "Removed $($App.title ?? $ExoAppId) for everyone."
        } else {
            Set-CIPPIntegratedApp -TenantFilter $TenantFilter -Command $Command -App $App -Members $Members -Everyone:($AssignTo -eq 'Everyone') -Headers $Headers -APIName $APIName
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to $($Command.ToLower()) $($App.title ?? $App.titleId): $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
