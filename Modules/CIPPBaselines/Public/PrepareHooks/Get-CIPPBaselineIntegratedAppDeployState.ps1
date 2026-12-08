function Get-CIPPBaselineIntegratedAppDeployState {
    <#
    .SYNOPSIS
        Prepare hook for IntegratedAppDeploy: is this instance's app deployed to the people it names.
    .DESCRIPTION
        One instance grades ONE app: a catalog app (titleId) or a custom app package (custom:<template GUID>, uploaded
        on the Integrated App Templates page). Grades that the app is deployed (catalog app by titleId, custom app by
        manifest id), that its assignment category matches (Everyone, or SpecificUsers for groups) and, for custom
        apps, that the deployed version is not older than the uploaded package. An Outlook add-in manifest (.xml) is
        graded against Exchange's org add-ins, and for groups also on the exact people: the groups' direct members with
        their own mailbox, from the Groups and Mailboxes caches. The app and assignment are carried on Current as a
        template for the executor.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        $TenantFilter
    )

    $Picked = $Item.Variables.app
    $AppLabel = "$($Picked.label)"
    if ($Picked -is [System.Management.Automation.PSCustomObject] -and $null -ne $Picked.PSObject.Properties['value']) { $Picked = $Picked.value }
    $Picked = "$Picked"
    if ([string]::IsNullOrWhiteSpace($Picked)) { return @{ Current = $null; NoDataReason = 'no app is selected'; ConfigError = $true } }
    if ([string]::IsNullOrWhiteSpace($AppLabel)) { $AppLabel = $Picked }

    $AssignTo = $Item.Variables.AssignTo
    if ($AssignTo -is [System.Management.Automation.PSCustomObject] -and $null -ne $AssignTo.PSObject.Properties['value']) { $AssignTo = $AssignTo.value }
    $Groups = @(foreach ($Name in "$($Item.Variables.customGroup)".Split(',')) { if ($Name.Trim()) { $Name.Trim() } })
    $Assignment = if ("$AssignTo" -eq 'customGroup') {
        if ($Groups.Count -eq 0) { return @{ Current = $null; NoDataReason = "'$AppLabel' is set to deploy to specific groups but no group names are entered"; ConfigError = $true } }
        [PSCustomObject]@{ type = 'Groups'; groups = $Groups }
    } else {
        [PSCustomObject]@{ type = 'Everyone'; groups = @() }
    }

    $Template = $null
    if ($Picked.StartsWith('custom:')) {
        $ParsedId = [guid]::Empty
        if ([guid]::TryParse($Picked.Substring(7), [ref]$ParsedId)) {
            $Table = Get-CippTable -tablename 'templates'
            foreach ($Row in (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'IntegratedAppTemplate' and RowKey eq '$ParsedId'")) {
                $Template = try { $Row.JSON | ConvertFrom-Json -Depth 10 -ErrorAction Stop } catch { $null }
            }
        }
        if (-not $Template.custom.manifestId) {
            return @{ Current = $null; NoDataReason = "the custom app '$AppLabel' could not be found on the Integrated App Templates page"; ConfigError = $true }
        }
        $Template.assignment = $Assignment
    } else {
        $Template = [PSCustomObject]@{ displayName = $AppLabel; appKind = 'Store'; store = [PSCustomObject]@{ titleId = $Picked; title = $AppLabel }; assignment = $Assignment }
    }
    $IsCustom = "$($Template.appKind)" -eq 'Custom'

    # Outlook add-in manifests (.xml) are installed through Exchange, so they grade against Exchange's org add-ins.
    if ($IsCustom -and "$($Template.custom.manifestType)" -eq 'OfficeXml') {
        $AddIns = @(Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type 'IntegratedAppsOutlook' -Fields 'appId', 'appVersion', 'providedTo', 'defaultStateForUser', 'userList')
        if ($AddIns.Count -eq 0 -and -not (Test-CIPPBaselineCacheCollected -TenantFilter $TenantFilter -Type 'IntegratedAppsOutlook')) {
            return @{ Current = $null; NoDataReason = 'the Outlook add-ins cache could not be collected for this tenant' }
        }
        $Installed = $null
        foreach ($AddIn in $AddIns) { if ("$($AddIn.appId)" -eq "$($Template.custom.manifestId)") { $Installed = $AddIn; break } }
        $Have = $null; $Want = $null
        $UpToDate = if ([version]::TryParse("$($Installed.appVersion)", [ref]$Have) -and [version]::TryParse("$($Template.custom.version)", [ref]$Want)) { $Have -ge $Want } else { "$($Installed.appVersion)" -eq "$($Template.custom.version)" }
        # Templates install these always on, so a user-optional add-in is drift too.
        $Expected = [ordered]@{ deployed = $true; assignedTo = 'Everyone'; alwaysOn = $true; version = "$($Template.custom.version)" }
        $Current = [ordered]@{
            deployed   = [bool]$Installed
            assignedTo = "$($Installed.providedTo)"
            alwaysOn   = "$($Installed.defaultStateForUser)" -eq 'AlwaysEnabled'
            version    = if ($UpToDate) { "$($Template.custom.version)" } else { "$($Installed.appVersion)" }
        }
        # Exchange limits an add-in to people, not groups: grade the group members who have their own mailbox, by UPN.
        if ($Assignment.type -eq 'Groups') {
            $Mailboxes = @(Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type 'Mailboxes' -CollectorArgs @{ Types = 'None' } -Fields 'ExternalDirectoryObjectId', 'recipientTypeDetails', 'UPN')
            $GroupRows = @(Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type 'Groups' -Fields 'id', 'displayName', 'members')
            $WantIds = try { @(Get-CIPPOutlookAddInUserList -Group $Groups -Groups $GroupRows -Mailboxes $Mailboxes) } catch { return @{ Current = $null; NoDataReason = $_.Exception.Message; ConfigError = $true } }
            $UpnById = @{}
            foreach ($Mailbox in $Mailboxes) { if ($Mailbox.ExternalDirectoryObjectId) { $UpnById["$($Mailbox.ExternalDirectoryObjectId)".ToLowerInvariant()] = "$($Mailbox.UPN)" } }
            $Expected.assignedTo = 'SpecificUsers'
            $Expected.users = (@(foreach ($Id in $WantIds) { $UpnById[$Id] ?? $Id }) | Sort-Object) -join ', '
            $Current.users = (@(foreach ($Id in @($Installed.userList)) { if ($Id) { $UpnById["$Id".ToLowerInvariant()] ?? "$Id" } }) | Sort-Object) -join ', '
        }
        $CurrentObject = [PSCustomObject]$Current
        $CurrentObject.PSObject.Properties.Add([psnoteproperty]::new('templateBody', $Template))
        return @{
            Expected = [PSCustomObject]$Expected
            Current  = $CurrentObject
        }
    }

    $Apps = @(Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type 'IntegratedApps' -Fields 'titleId', 'manifestId', 'currentVersion', 'userAssignmentCategory')
    if ($Apps.Count -eq 0 -and -not (Test-CIPPBaselineCacheCollected -TenantFilter $TenantFilter -Type 'IntegratedApps')) {
        return @{ Current = $null; NoDataReason = 'the integrated apps cache could not be collected for this tenant' }
    }
    $Existing = $null
    foreach ($App in $Apps) {
        if (($IsCustom -and "$($App.manifestId)" -eq "$($Template.custom.manifestId)") -or (-not $IsCustom -and "$($App.titleId)" -eq $Picked)) { $Existing = $App; break }
    }

    $WantCategory = if ($Assignment.type -eq 'Groups') { 'SpecificUsers' } else { 'Everyone' }
    $Expected = [ordered]@{ deployed = $true; assignedTo = $WantCategory }
    $Current = [ordered]@{ deployed = [bool]$Existing; assignedTo = "$($Existing.userAssignmentCategory)" }
    if ($IsCustom) {
        $Expected.version = "$($Template.custom.version)"
        $Have = $null; $Want = $null
        $UpToDate = if ([version]::TryParse("$($Existing.currentVersion)", [ref]$Have) -and [version]::TryParse("$($Template.custom.version)", [ref]$Want)) { $Have -ge $Want } else { "$($Existing.currentVersion)" -eq "$($Template.custom.version)" }
        # A newer deployed version also satisfies the package.
        $Current.version = if ($UpToDate) { "$($Template.custom.version)" } else { "$($Existing.currentVersion)" }
    }

    $CurrentObject = [PSCustomObject]$Current
    # Carried for the executor, not graded.
    $CurrentObject.PSObject.Properties.Add([psnoteproperty]::new('templateBody', $Template))

    @{
        Expected = [PSCustomObject]$Expected
        Current  = $CurrentObject
    }
}
