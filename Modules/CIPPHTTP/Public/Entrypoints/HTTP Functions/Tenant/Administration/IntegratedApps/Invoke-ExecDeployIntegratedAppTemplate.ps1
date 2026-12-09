function Invoke-ExecDeployIntegratedAppTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.IntegratedApps.ReadWrite
    .SYNOPSIS
        Deploy an Integrated app template, or an uploaded app package, to tenants
    .DESCRIPTION
        Deploys an Integrated app template to each selected tenant: deploys the store app, or uploads and deploys the
        custom app (or updates it when an older version is deployed), assigned as the template says. Send package
        (a .zip app package or .xml Outlook add-in manifest) instead of templateId to deploy a file without saving a
        template, to everyone or to the chosen users and groups.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Headers = $Request.Headers
    $APIName = $Request.Params.CIPPEndpoint
    $TemplateId = "$($Request.Body.templateId.value ?? $Request.Body.templateId ?? $Request.Body.ID)"
    $SelectedTenants = @(foreach ($Tenant in @($Request.Body.selectedTenants)) { if ($Tenant) { "$($Tenant.value ?? $Tenant.defaultDomainName ?? $Tenant)" } })
    $ParsedId = [guid]::Empty
    # An uploaded app package (base64 or data URL), deployed instead of a saved template
    $PackageFile = "$($Request.Body.package)"
    # Everyone or Specific (users and groups), for an uploaded package
    $AssignTo = "$($Request.Body.assignTo.value ?? $Request.Body.assignTo)"
    $UserIds = @(foreach ($User in @($Request.Body.users)) { if ($User) { "$($User.value ?? $User)" } })
    $GroupIds = @(foreach ($Group in @($Request.Body.groups)) { if ($Group) { "$($Group.value ?? $Group)" } })

    if (-not $PackageFile -and (-not $TemplateId -or -not [guid]::TryParse($TemplateId, [ref]$ParsedId))) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'templateId is required' } })
    }
    if ($SelectedTenants.Count -eq 0) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Select at least one tenant' } })
    }

    # Tenant scope: a scoped role must not reach tenants outside its allowed set through selectedTenants.
    $AllowedTenants = Test-CippAccess -Request $Request -TenantList
    if ('AllTenants' -notin $AllowedTenants) {
        $AllowedTenantList = (Get-Tenants -IncludeErrors) | Where-Object { $_.customerId -in $AllowedTenants }
        $SelectedTenants = @($SelectedTenants | Where-Object { $_ -in $AllowedTenantList.defaultDomainName })
    }

    $Template = $null
    $PackageData = $null
    if ($PackageFile) {
        if ($AssignTo -ne 'Everyone' -and $UserIds.Count + $GroupIds.Count -eq 0) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose everyone or at least one user or group.' } })
        }
        try {
            $Parsed = ConvertFrom-CIPPIntegratedAppPackage -Package $PackageFile -FileName "$($Request.Body.fileName)"
        } catch {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = $_.Exception.Message } })
        }
        $PackageData = $Parsed.Base64
        $Template = [PSCustomObject]@{
            displayName = $Parsed.Custom.title
            appKind     = 'Custom'
            custom      = [PSCustomObject]$Parsed.Custom
            assignment  = [PSCustomObject]@{ type = $(if ($AssignTo -eq 'Everyone') { 'Everyone' } else { 'Groups' }); groups = $GroupIds; users = $UserIds }
        }
    } else {
        $Table = Get-CippTable -tablename 'templates'
        foreach ($Row in (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'IntegratedAppTemplate' and RowKey eq '$ParsedId'")) { $Template = $Row.JSON | ConvertFrom-Json -Depth 10 }
    }
    if (-not $Template) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::NotFound; Body = @{ Results = 'Template not found' } })
    }

    $Failed = 0
    $Results = foreach ($Domain in $SelectedTenants) {
        try {
            $Message = Invoke-CIPPIntegratedAppTemplate -TenantFilter $Domain -Template $Template -PackageData $PackageData -Headers $Headers -APIName $APIName
            [PSCustomObject]@{ resultText = "$($Domain): $Message"; state = 'success' }
        } catch {
            $Failed++
            $ErrorMessage = Get-CippException -Exception $_
            $Text = "$($Domain): Failed to deploy '$($Template.displayName)': $($ErrorMessage.NormalizedError)"
            Write-LogMessage -headers $Headers -API $APIName -tenant $Domain -message $Text -Sev 'Error' -LogData $ErrorMessage
            [PSCustomObject]@{ resultText = $Text; state = 'error' }
        }
    }

    return ([HttpResponseContext]@{
            StatusCode = Get-CippBulkStatusCode -Total $SelectedTenants.Count -Failed $Failed
            Body       = @{ Results = @($Results) }
        })
}
