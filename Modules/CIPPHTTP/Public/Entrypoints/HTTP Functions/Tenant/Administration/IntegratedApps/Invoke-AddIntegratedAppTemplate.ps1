function Invoke-AddIntegratedAppTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.IntegratedApps.ReadWrite
    .SYNOPSIS
        Add or update an Integrated app template
    .DESCRIPTION
        Saves an Integrated app template: a store app from the Microsoft 365 app catalog, or a custom app package
        (.zip with a Teams / Microsoft 365 app manifest), plus who gets it (everyone, groups by name, or no one).
        Pass GUID to update an existing template; a custom template keeps its package unless a new one is sent.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Headers = $Request.Headers
    $APIName = $Request.Params.CIPPEndpoint
    $GUID = "$($Request.Body.GUID)"
    $AppKind = switch ("$($Request.Body.appKind.value ?? $Request.Body.appKind)") {
        'Store' { 'Store' }
        'Custom' { 'Custom' }
    }
    # Everyone, Groups (matched by display name in each tenant) or None
    $AssignmentType = switch ("$($Request.Body.assignment.type.value ?? $Request.Body.assignment.type)") {
        'Groups' { 'Groups' }
        'None' { 'None' }
        default { 'Everyone' }
    }
    $Groups = @(foreach ($Group in @($Request.Body.assignment.groups)) { $Name = "$($Group.value ?? $Group)".Trim(); if ($Name) { $Name } })

    if (-not (Test-CippTemplateWriteAccess -PartitionKey 'IntegratedAppTemplate' -RowKey $GUID)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = 'Roles limited to specific tenants cannot change or remove shared templates.' } })
    }
    $ParsedGuid = [guid]::Empty
    if ($GUID -and -not [guid]::TryParse($GUID, [ref]$ParsedGuid)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'GUID is not a valid template id' } })
    }
    if (-not $Request.Body.displayName) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'displayName is required' } })
    }
    if (-not $AppKind) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'appKind must be Store or Custom' } })
    }
    if ($AppKind -eq 'Store' -and -not $Request.Body.store.titleId) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose a store app for the template.' } })
    }
    if ($AssignmentType -eq 'Groups' -and $Groups.Count -eq 0) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Add at least one group name, or assign the app to everyone.' } })
    }

    $Table = Get-CippTable -tablename 'templates'
    $Existing = $null
    if ($GUID) {
        $SafeGuid = ConvertTo-CIPPODataFilterValue -Value $GUID -Type Guid
        foreach ($Row in (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'IntegratedAppTemplate' and RowKey eq '$SafeGuid'")) { $Existing = $Row.JSON | ConvertFrom-Json -Depth 10 }
    } else {
        $GUID = (New-Guid).Guid
    }

    # A custom app package is read now so a bad file is refused before anything is saved.
    $Custom = $null
    $PackageBase64 = $null
    if ($AppKind -eq 'Custom') {
        $PackageData = "$($Request.Body.package)"
        if ($PackageData) {
            try {
                $Parsed = ConvertFrom-CIPPIntegratedAppPackage -Package $PackageData -FileName "$($Request.Body.fileName)" -DisplayName "$($Request.Body.displayName)"
            } catch {
                return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = $_.Exception.Message } })
            }
            $PackageBase64 = $Parsed.Base64
            $Custom = $Parsed.Custom
            $Custom.packageId = (New-Guid).Guid
        } elseif ($Existing.custom.packageId) {
            $Custom = $Existing.custom
        } else {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Upload the app package (.zip) for a custom app template.' } })
        }
    }

    try {
        $Template = [ordered]@{
            GUID        = $GUID
            displayName = "$($Request.Body.displayName)"
            description = "$($Request.Body.description)"
            appKind     = $AppKind
            assignment  = [ordered]@{ type = $AssignmentType; groups = @($Groups) }
        }
        if ($AppKind -eq 'Store') {
            $Store = $Request.Body.store
            $Template.store = [ordered]@{
                titleId              = "$($Store.titleId)"
                assetId              = "$($Store.assetId)"
                activeDirectoryAppId = "$($Store.activeDirectoryAppId)"
                appType              = "$($Store.appType)"
                title                = "$($Store.title)"
            }
        } else {
            $Template.custom = $Custom
        }

        if ($PackageBase64) {
            $PackageTable = Get-CippTable -tablename 'IntegratedAppPackages'
            Add-CIPPAzDataTableEntity @PackageTable -Force -Entity @{ PartitionKey = 'Package'; RowKey = $Custom.packageId; Data = $PackageBase64; fileName = $Custom.fileName }
        }
        Add-CIPPAzDataTableEntity @Table -Force -Entity @{
            PartitionKey = 'IntegratedAppTemplate'
            RowKey       = $GUID
            JSON         = [string](ConvertTo-Json -InputObject $Template -Depth 10 -Compress)
        }
        # The replaced package goes only once the template points at the new one.
        $OldPackageId = "$($Existing.custom.packageId)"
        if ($OldPackageId -and $OldPackageId -ne "$($Template.custom.packageId)") {
            $PackageTable = Get-CippTable -tablename 'IntegratedAppPackages'
            Remove-CIPPAzDataTableEntity @PackageTable -Entity @{ PartitionKey = 'Package'; RowKey = $OldPackageId } -Force
        }

        $Result = "Saved integrated app template '$($Template.displayName)'"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message "$Result ($GUID)" -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to save integrated app template: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
