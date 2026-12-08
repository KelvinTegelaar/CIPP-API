function Set-CIPPIntegratedApp {
    <#
    .SYNOPSIS
        Deploys, removes, updates, allows, blocks or unblocks an Integrated app (Microsoft 365 admin center).
    .DESCRIPTION
        Sends the same request the admin center's Integrated apps page sends. DEPLOY, UNDEPLOY and UPDATEAPP go to
        /apps; ALLOW, BLOCK and UNBLOCK change who can install the app and go to /availableApps. Microsoft finishes
        the request asynchronously; this waits up to 30 seconds on its status and throws when Microsoft rejects it.
    .PARAMETER App
        An app row (Get-CIPPIntegratedApps or an uploadCustomApp appDetail): titleId, assetId, activeDirectoryAppId,
        currentVersion, appType, mosOperationId (custom app uploads), title.
    .PARAMETER Members
        Users and groups for DEPLOY and ALLOW: @{ Id = '<object id>'; Type = 'User' | 'Group' }.
    .PARAMETER Everyone
        DEPLOY or ALLOW for every user instead of Members.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TenantFilter,
        [Parameter(Mandatory)][ValidateSet('DEPLOY', 'UNDEPLOY', 'ALLOW', 'BLOCK', 'UNBLOCK', 'UPDATEAPP')][string]$Command,
        [Parameter(Mandatory)]$App,
        [object[]]$Members = @(),
        [switch]$Everyone,
        $Headers,
        [string]$APIName = 'IntegratedApps'
    )

    if ([string]::IsNullOrWhiteSpace($App.titleId)) { throw [System.ArgumentException]::new('The app has no titleId.') }
    if ($Command -in 'DEPLOY', 'ALLOW' -and -not $Everyone -and @($Members).Count -eq 0) {
        throw [System.ArgumentException]::new("Choose everyone or at least one user or group to $($Command.ToLower()) $($App.title ?? $App.titleId) for.")
    }
    # wxpo:<manifest id> = an XML Outlook add-in uploaded in the admin center: Microsoft wants the manifest id as
    # ProductID and a null TitleID (with the titleId set, removal fails with "Failed to load agent details").
    # Deploying one needs its manifest URL and a tenant admin's own sign-in (partners get AoboUserDetected), so CIPP
    # only removes these; Outlook add-ins are deployed from templates, through Exchange.
    $ManifestId = if ("$($App.titleId)".StartsWith('wxpo:')) { "$($App.titleId)".Substring(5) }
    if ($ManifestId -and $Command -ne 'UNDEPLOY') {
        throw [System.ArgumentException]::new("$($App.title ?? $ManifestId) is an Outlook add-in uploaded in the admin center; it can only be removed here. Deploy Outlook add-ins from an integrated app template instead.")
    }

    $Body = [ordered]@{
        Locale                 = 'en-US'
        ContentMarket          = 'en-US'
        WorkloadManagementList = @([ordered]@{
                AppsourceAssetID      = if ($App.assetId) { "$($App.assetId)" } else { $null }
                ProductID             = $ManifestId ?? "$($App.titleId)"
                Command               = $Command
                ActiveDirectoryAppId  = if ($App.activeDirectoryAppId) { "$($App.activeDirectoryAppId)" } else { $null }
                Version               = "$($App.currentVersion)"
                AppType               = "$($App.appType)"
                ApplicationTemplateId = $null
                Workload              = $ManifestId ? 'WXPO' : 'MetaOS'
                MosOperationId        = if ($App.mosOperationId) { "$($App.mosOperationId)" } else { $null }
                TitleID               = $ManifestId ? $null : "$($App.titleId)"
                Partner               = 'Unknown'
            })
    }
    if ($Command -in 'DEPLOY', 'UNDEPLOY', 'ALLOW') {
        # The admin center removes an XML add-in with the everyone shape and no members (proved with GDAP).
        $Body.UserAssignmentDetails = if ($Everyone -or ($ManifestId -and $Command -eq 'UNDEPLOY')) {
            [ordered]@{ Members = @(); DeployToEveryone = $true; UserAssignmentCategory = 'Everyone' }
        } else {
            [ordered]@{ Members = @($Members); DeployToEveryone = $false; UserAssignmentCategory = ($Command -eq 'ALLOW' ? 'SpecificUsers' : 'None') }
        }
    }
    if ($Command -eq 'DEPLOY') { $Body.DeploymentRolloutType = 'FullRollout' }
    if ($Command -eq 'UNDEPLOY') { $Body.DeploymentRolloutType = 'None' }
    $Body.SendEmailToUsers = $false

    $Path = if ($Command -in 'ALLOW', 'BLOCK', 'UNBLOCK') { 'availableApps' } else { 'apps' }
    $Response = New-GraphPOSTRequest -uri "https://admin.microsoft.com/fd/addins/api/$Path" -tenantid $TenantFilter -scope 'https://admin.microsoft.com/.default' -body (ConvertTo-Json -InputObject $Body -Depth 10 -Compress)
    if ($Response.udStatusCode -ne 'Success') {
        throw "Microsoft did not accept the change to $($App.title ?? $App.titleId): $($Response.responseBody ?? $Response.errorMessage ?? $Response.udStatusCode)"
    }

    $Name = $App.title ?? $App.titleId
    # Microsoft accepts the request first and finishes it asynchronously (3-6 s normally). Waiting briefly reports a
    # rejection instead of a false success; past 30 s the change keeps running and is reported as in progress.
    $State = $null
    if ($Response.appManagementRequestID) {
        $StatusPath = if ($Path -eq 'availableApps') { 'appAvailabilityRequestStatus' } else { 'deploymentRequestStatus' }
        foreach ($Attempt in 1..15) {
            Start-Sleep -Seconds 2
            $State = @((New-GraphGetRequest -uri "https://admin.microsoft.com/fd/addins/api/$StatusPath/$($Response.appManagementRequestID)" -tenantid $TenantFilter -scope 'https://admin.microsoft.com/.default' -NoPagination $true).appsManagementStatus)[0]
            if ($State.status -and $State.status -ne 'InProgress') { break }
        }
    }
    if ($State.status -eq 'Failed') {
        $Reason = "$($State.errorReason)"
        $Friendly = if ($Reason -match 'not authorized to \w+ ?title Agent objects|Agent objects') {
            "Microsoft treats $Name as an agent (it has a bot or message extension), and managing agents needs the AI Administrator role. Add it to the tenant's GDAP relationship and map it to CIPP's group."
        } elseif ($Reason -match 'message = (.+?)(?: and status code|$)') {
            $Matches[1]
        } else { $Reason }
        throw "Microsoft could not $($Command.ToLower()) ${Name}: $Friendly"
    }
    $Who = if ($Everyone) { 'everyone' } else { "$(@($Members).Count) user(s) or group(s)" }
    $Message = switch ($Command) {
        'DEPLOY' { "Deployed $Name to $Who" }
        'UNDEPLOY' { "Removed $Name" }
        'UPDATEAPP' { "Updated $Name to version $($App.currentVersion)" }
        'ALLOW' { "Allowed $Who to install $Name" }
        'BLOCK' { "Blocked $Name" }
        'UNBLOCK' { "Unblocked $Name" }
    }
    Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Info
    if ($State.status -eq 'Success') { return "$Message." }
    "$Message. Microsoft is still applying the change, which can take a few minutes."
}
