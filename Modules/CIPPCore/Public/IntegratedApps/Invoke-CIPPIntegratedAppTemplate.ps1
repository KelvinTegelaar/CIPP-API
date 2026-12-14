function Invoke-CIPPIntegratedAppTemplate {
    <#
    .SYNOPSIS
        Brings one tenant in line with an Integrated app template.
    .DESCRIPTION
        Store app: deploys it when it is not deployed. Custom app: uploads the template's package and deploys it, or
        uploads it as an update when the deployed version is older. A deployed app whose assignment category differs
        from the template (everyone vs specific groups) is deployed again with the template's assignment.
        Template groups are matched by display name in the tenant. An Outlook add-in manifest (.xml) is installed through
        Exchange Online (New-App -OrganizationApp): for everyone, for the template groups' members who have their own
        mailbox (from CIPP's cached groups and mailboxes), or for everyone to turn on themselves (None). Returns a sentence describing what was done.
    .PARAMETER Template
        A parsed template from the 'templates' table, partition IntegratedAppTemplate.
    .PARAMETER DeployedApps
        Deployed app rows already read for this tenant (Get-CIPPIntegratedApps). Read live when omitted.
    .PARAMETER PackageData
        The custom app package as base64, for a package uploaded without saving a template. Read from the template's
        stored package when omitted. Template assignment groups may then be object ids, and assignment.users user ids.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TenantFilter,
        [Parameter(Mandatory)]$Template,
        $Headers,
        [string]$APIName = 'IntegratedApps',
        $DeployedApps,
        [string]$PackageData
    )

    $Base = 'https://admin.microsoft.com/fd/addins/api'
    $Scope = 'https://admin.microsoft.com/.default'
    $IsCustom = "$($Template.appKind)" -eq 'Custom'
    if (-not $IsCustom -and -not $Template.store.titleId) { throw [System.ArgumentException]::new("Template '$($Template.displayName)' has no store app.") }
    if ($IsCustom -and -not $Template.custom.packageId -and -not $PackageData) { throw [System.ArgumentException]::new("Template '$($Template.displayName)' has no app package.") }

    # Office add-in manifests (.xml) install through Exchange: the admin center's add-in API refuses partner access.
    if ($IsCustom -and "$($Template.custom.manifestType)" -eq 'OfficeXml') {
        $Name = $Template.custom.title ?? $Template.displayName
        # Groups go to their members' own mailboxes (Set-App takes no groups); None leaves it available but off.
        $WantUsers = @()
        $Audience = switch ("$($Template.assignment.type)") {
            'Groups' {
                $GroupNames = @(foreach ($GroupName in @($Template.assignment.groups)) { "$($GroupName.value ?? $GroupName)" })
                $WantUsers = @(Get-CIPPOutlookAddInUserList -Group $GroupNames -UserId @($Template.assignment.users) -Groups @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'Groups' -Fields 'id', 'displayName', 'members') -Mailboxes @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'Mailboxes' -Fields 'ExternalDirectoryObjectId', 'recipientTypeDetails'))
                @{ ProvidedTo = 'SpecificUsers'; UserList = $WantUsers; DefaultStateForUser = 'AlwaysEnabled' }
            }
            'None' { @{ ProvidedTo = 'Everyone'; DefaultStateForUser = 'Disabled' } }
            default { @{ ProvidedTo = 'Everyone'; DefaultStateForUser = 'AlwaysEnabled' } }
        }
        $Who = switch ($Audience.ProvidedTo) { 'SpecificUsers' { "$($WantUsers.Count) people" } default { if ($Audience.DefaultStateForUser -eq 'Disabled') { 'everyone to turn on themselves' } else { 'everyone' } } }
        $Installed = $null
        foreach ($App in @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-App' -cmdParams @{ OrganizationApp = $true })) { if ("$($App.AppId)" -eq "$($Template.custom.manifestId)") { $Installed = $App; break } }
        $Have = $null; $Want = $null
        $Older = $Installed -and $(if ([version]::TryParse("$($Installed.AppVersion)", [ref]$Have) -and [version]::TryParse("$($Template.custom.version)", [ref]$Want)) { $Have -lt $Want } else { "$($Installed.AppVersion)" -ne "$($Template.custom.version)" })
        $HaveUsers = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($Id in @($Installed.UserList)) { if ($Id) { [void]$HaveUsers.Add("$Id") } }
        if (-not $Installed -or $Older) {
            if (-not $PackageData) {
                $PackageTable = Get-CippTable -tablename 'IntegratedAppPackages'
                $SafeId = ConvertTo-CIPPODataFilterValue -Value "$($Template.custom.packageId)" -Type Guid
                foreach ($Row in (Get-CIPPAzDataTableEntity @PackageTable -Filter "PartitionKey eq 'Package' and (RowKey eq '$SafeId' or OriginalEntityId eq '$SafeId')")) { if ($Row.RowKey -eq "$($Template.custom.packageId)") { $PackageData = $Row.Data; break } }
            }
            if (-not $PackageData) { throw [System.Management.Automation.ItemNotFoundException]::new("The add-in manifest for template '$($Template.displayName)' is missing. Upload it again on the template.") }
            # Installing again with a higher version updates the add-in in place.
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-App' -cmdParams (@{ OrganizationApp = $true; FileData = [Convert]::FromBase64String($PackageData) } + $Audience)
            $Message = if ($Older) { "Updated $Name from $($Installed.AppVersion) to $($Template.custom.version)" } else { "Installed $Name $($Template.custom.version) for $Who" }
        } elseif ("$($Installed.ProvidedTo)" -ne $Audience.ProvidedTo -or "$($Installed.DefaultStateForUser)" -ne $Audience.DefaultStateForUser -or ($Audience.ProvidedTo -eq 'SpecificUsers' -and -not $HaveUsers.SetEquals([string[]]$WantUsers))) {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-App' -cmdParams (@{ OrganizationApp = $true; Identity = "$($Template.custom.manifestId)" } + $Audience)
            $Message = "Changed $Name to be installed for $Who"
        } else {
            return "$Name is already installed and up to date"
        }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Info
        return $Message
    }

    $Everyone = "$($Template.assignment.type)" -eq 'Everyone'
    $Members = [System.Collections.Generic.List[object]]::new()
    if ("$($Template.assignment.type)" -eq 'Groups') {
        foreach ($GroupName in @($Template.assignment.groups)) {
            $Name = "$($GroupName.value ?? $GroupName)"
            if (-not $Name) { continue }
            if ([guid]::TryParse($Name, [ref][guid]::Empty)) { $Members.Add(@{ Id = $Name; Type = 'Group' }); continue }
            $SafeName = ConvertTo-CIPPODataFilterValue -Value $Name
            $Found = @(New-GraphGetRequest -uri "https://graph.microsoft.com/v1.0/groups?`$filter=displayName eq '$([uri]::EscapeDataString($SafeName))'&`$select=id,displayName" -tenantid $TenantFilter)
            if ($Found.Count -eq 0) { throw [System.Management.Automation.ItemNotFoundException]::new("Group '$Name' was not found in $TenantFilter.") }
            $Members.Add(@{ Id = $Found[0].id; Type = 'Group' })
        }
        foreach ($UserId in @($Template.assignment.users)) { if ($UserId) { $Members.Add(@{ Id = "$UserId"; Type = 'User' }) } }
    }
    $WantCategory = if ($Everyone) { 'Everyone' } elseif ($Members.Count -gt 0) { 'SpecificUsers' } else { $null }

    if ($null -eq $DeployedApps) { $DeployedApps = (Get-CIPPIntegratedApps -TenantFilter $TenantFilter -Type deployed).Apps }
    $Existing = $null
    foreach ($App in $DeployedApps) {
        if (($IsCustom -and $App.manifestId -and $App.manifestId -eq $Template.custom.manifestId) -or (-not $IsCustom -and $App.titleId -eq $Template.store.titleId)) { $Existing = $App; break }
    }

    $Name = $Template.custom.title ?? $Template.store.title ?? $Template.displayName
    $Done = [System.Collections.Generic.List[string]]::new()

    if ($IsCustom) {
        $Upload = $null
        if ($Existing) {
            $Have = $null; $Want = $null
            $Older = if ([version]::TryParse("$($Existing.currentVersion)", [ref]$Have) -and [version]::TryParse("$($Template.custom.version)", [ref]$Want)) { $Have -lt $Want } else { "$($Existing.currentVersion)" -ne "$($Template.custom.version)" }
            if ($Older) { $Upload = 'UPDATEAPP' }
        } else {
            $Upload = 'DEPLOY'
        }
        if ($Upload) {
            if (-not $PackageData) {
                $PackageTable = Get-CippTable -tablename 'IntegratedAppPackages'
                $SafeId = ConvertTo-CIPPODataFilterValue -Value "$($Template.custom.packageId)" -Type Guid
                foreach ($Row in (Get-CIPPAzDataTableEntity @PackageTable -Filter "PartitionKey eq 'Package' and (RowKey eq '$SafeId' or OriginalEntityId eq '$SafeId')")) { if ($Row.RowKey -eq "$($Template.custom.packageId)") { $PackageData = $Row.Data; break } }
            }
            if (-not $PackageData) { throw [System.Management.Automation.ItemNotFoundException]::new("The app package for template '$($Template.displayName)' is missing. Upload it again on the template.") }

            $Form = [System.Net.Http.MultipartFormDataContent]::new()
            try {
                $File = [System.Net.Http.ByteArrayContent]::new([Convert]::FromBase64String($PackageData))
                $File.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::new('application/x-zip-compressed')
                $Form.Add($File, 'AppFile', "$($Template.custom.fileName ?? 'app.zip')")
                $Fields = [ordered]@{}
                if ($Upload -eq 'UPDATEAPP') { $Fields.ProductId = "$($Existing.titleId)" }
                $Fields.Locale = 'en-US'
                $Fields.ContentMarket = 'en-US'
                $Fields.WorkloadType = 'MetaOS'
                $Fields.ActionType = $Upload
                foreach ($Field in $Fields.GetEnumerator()) { $Form.Add([System.Net.Http.StringContent]::new($Field.Value), $Field.Key) }
                # The CIPP REST helpers only send string bodies; multipart goes out with CIPP's token directly.
                $TokenHeaders = Get-GraphToken -tenantid $TenantFilter -scope $Scope
                $Uploaded = (Invoke-RestMethod -Uri "$Base/apps/uploadCustomApp?workloads=AzureActiveDirectory,WXPO,MetaOS,SharePoint" -Method POST -Headers $TokenHeaders -Body $Form).appDetail
            } finally {
                $Form.Dispose()
            }
            if (-not $Uploaded.titleId) { throw "Microsoft rejected the app package for '$($Template.displayName)'." }

            if ($Upload -eq 'DEPLOY') {
                $null = Set-CIPPIntegratedApp -TenantFilter $TenantFilter -Command DEPLOY -App $Uploaded -Members $Members -Everyone:$Everyone -Headers $Headers -APIName $APIName
                $Done.Add("uploaded and deployed $Name $($Uploaded.currentVersion)")
            } else {
                # An update upload still reports the deployed version as currentVersion; UPDATEAPP takes the new one.
                $Uploaded.currentVersion = "$($Template.custom.version)"
                $null = Set-CIPPIntegratedApp -TenantFilter $TenantFilter -Command UPDATEAPP -App $Uploaded -Headers $Headers -APIName $APIName
                $Done.Add("updated $Name from $($Existing.currentVersion) to $($Template.custom.version)")
            }
        }
    } elseif (-not $Existing) {
        # The catalog detail carries the store ids and current version a deploy needs.
        $StoreApp = (New-GraphGetRequest -uri "$Base/availableApps/$([uri]::EscapeDataString($Template.store.titleId))?workload=MetaOS" -tenantid $TenantFilter -scope $Scope -NoPagination $true).appDetail
        if (-not $StoreApp.titleId) { throw [System.Management.Automation.ItemNotFoundException]::new("$Name is not available in $TenantFilter's app catalog.") }
        $null = Set-CIPPIntegratedApp -TenantFilter $TenantFilter -Command DEPLOY -App $StoreApp -Members $Members -Everyone:$Everyone -Headers $Headers -APIName $APIName
        $Done.Add("deployed $Name")
    }

    # Deploying again with a new assignment is how the admin center changes who has an app (not verified against a tenant yet).
    if ($Existing -and $WantCategory -and "$($Existing.userAssignmentCategory)" -ne $WantCategory) {
        $null = Set-CIPPIntegratedApp -TenantFilter $TenantFilter -Command DEPLOY -App $Existing -Members $Members -Everyone:$Everyone -Headers $Headers -APIName $APIName
        $Done.Add("changed who has $Name to $(if ($Everyone) { 'everyone' } else { 'the chosen groups' })")
    }

    if ($Done.Count -eq 0) { return "$Name is already deployed and up to date" }
    $Sentence = $Done -join ', '
    "$($Sentence.Substring(0, 1).ToUpper())$($Sentence.Substring(1))"
}
