function Invoke-AddChocoApp {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Endpoint.Application.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers


    $ChocoApp = $Request.Body
    $PackageName = [string]$ChocoApp.PackageName
    if ([string]::IsNullOrWhiteSpace($PackageName)) {
        $Result = 'PackageName is required.'
        Write-LogMessage -headers $Headers -API $APIName -message $Result -Sev 'Warning'
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ 'Results' = $Result }
            })
    }

    if (-not [regex]::IsMatch($PackageName, '^[A-Za-z0-9][A-Za-z0-9._-]*$')) {
        $Result = "Invalid PackageName '$PackageName'. Allowed characters: letters, numbers, dot, underscore, hyphen."
        Write-LogMessage -headers $Headers -API $APIName -message $Result -Sev 'Warning'
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ 'Results' = $Result }
            })
    }

    $AppTemplatePath = Join-Path $env:CIPPRootPath 'AddChocoApp\Choco.app.json'
    $intuneBody = Get-Content -LiteralPath $AppTemplatePath -Raw | ConvertFrom-Json
    $AssignTo = $Request.Body.AssignTo -eq 'customGroup' ? $Request.Body.CustomGroup : $Request.Body.AssignTo
    $ExcludeGroup = $Request.Body.excludeGroup
    # Group ids from the deploy drawer's single-tenant picker. CustomGroup/excludeGroup still
    # carry the display names for logging and as a fallback if the ids are ever dropped.
    $GroupIds = @($Request.Body.GroupIds | Where-Object { $_ })
    $ExcludeGroupIds = @($Request.Body.ExcludeGroupIds | Where-Object { $_ })
    $intuneBody.description = $ChocoApp.description
    $intuneBody.displayName = $ChocoApp.ApplicationName
    $intuneBody.installExperience.runAsAccount = if ($ChocoApp.InstallAsSystem) { 'system' } else { 'user' }
    $intuneBody.installExperience.deviceRestartBehavior = if ($ChocoApp.DisableRestart) { 'suppress' } else { 'allow' }
    $PackageNameArg = ConvertTo-CIPPSafePwshArg -Value $PackageName
    $intuneBody.UninstallCommandLine = "powershell.exe -ExecutionPolicy Bypass .\Uninstall.ps1 -Packagename $PackageNameArg"
    $intuneBody.detectionRules[0].path = "$($ENV:SystemDrive)\programdata\chocolatey\lib"
    $intuneBody.detectionRules[0].fileOrFolderName = $PackageName

    $Tenants = (Resolve-CippBulkSelectedTenant -Request $Request -SelectedTenants $Request.Body.selectedTenants).defaultDomainName

    $Results = foreach ($Tenant in $Tenants) {
        try {
            # Apply CIPP text replacement for tenant-specific variables
            $TenantIntuneBody = $intuneBody | ConvertTo-Json -Depth 15 | ConvertFrom-Json
            $TenantIntuneBody.installCommandLine = "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename $PackageNameArg"
            if ($ChocoApp.customrepo) {
                $CustomRepoArg = ConvertTo-CIPPSafePwshArg -Value (Get-CIPPTextReplacement -TenantFilter $Tenant -Text ([string]$ChocoApp.CustomRepo))
                $TenantIntuneBody.installCommandLine = $TenantIntuneBody.installCommandLine + " -CustomRepo $CustomRepoArg"
            }
            if ($ChocoApp.customArguments) {
                $CustomArgumentsArg = ConvertTo-CIPPSafePwshArg -Value (Get-CIPPTextReplacement -TenantFilter $Tenant -Text ([string]$ChocoApp.customArguments))
                $TenantIntuneBody.installCommandLine = $TenantIntuneBody.installCommandLine + " -CustomArguments $CustomArgumentsArg"
            }

            # All Tenants has no values of its own: the upload builds the body for each tenant from the fields below.
            $CommandLine = $TenantIntuneBody.installCommandLine
            if ($Tenant -eq 'AllTenants') { $TenantIntuneBody = $null }

            $CompleteObject = [PSCustomObject]@{
                tenant             = $Tenant
                ApplicationName    = $ChocoApp.ApplicationName
                cmdLine            = $CommandLine
                PackageName        = $PackageName
                CustomRepo         = $ChocoApp.CustomRepo
                customArguments    = $ChocoApp.customArguments
                description        = $ChocoApp.description
                InstallAsSystem    = $ChocoApp.InstallAsSystem
                DisableRestart     = $ChocoApp.DisableRestart
                assignTo           = $AssignTo
                excludeGroup       = $ExcludeGroup
                GroupIds           = $GroupIds
                ExcludeGroupIds    = $ExcludeGroupIds
                InstallationIntent = $Request.Body.InstallationIntent
                AlsoAvailable      = $Request.Body.AlsoAvailable
                IntuneBody         = $TenantIntuneBody
            } | ConvertTo-Json -Depth 15
            $Table = Get-CippTable -tablename 'apps'
            $Table.Force = $true
            Add-CIPPAzDataTableEntity @Table -Entity @{
                JSON         = "$CompleteObject"
                RowKey       = "$((New-Guid).GUID)"
                PartitionKey = 'apps'
            }
            "Successfully added Choco App for $($Tenant) to queue."
            Write-LogMessage -headers $Headers -API $APIName -tenant $Tenant -message "Successfully added Choco App $($intuneBody.DisplayName) to queue" -Sev 'Info'
        } catch {
            "Failed adding Choco App for $($Tenant) to queue"
            Write-LogMessage -headers $Headers -API $APIName -tenant $Tenant -message "Failed to add Chocolatey Application $($intuneBody.DisplayName) to queue" -Sev 'Error'
        }
    }

    $body = [PSCustomObject]@{'Results' = $Results }

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = $body
        })
}
