function Invoke-AddMSPApp {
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


    $RMMApp = $Request.Body
    $RmmName = [string]$RMMApp.RMMName.value
    $SupportedRmmApps = @('datto', 'ninja', 'Huntress', 'syncro', 'NCentral', 'automate', 'cwcommand')

    if ([string]::IsNullOrWhiteSpace($RmmName) -or $SupportedRmmApps -notcontains $RmmName) {
        $Message = "Unknown MSP app type '{0}'. Supported values: {1}" -f $RmmName, ($SupportedRmmApps -join ', ')
        Write-LogMessage -headers $Headers -API $APIName -message $Message -Sev 'Warning'
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = [PSCustomObject]@{ Results = @($Message) }
            })
    }

    $AssignTo = $Request.Body.AssignTo -eq 'customGroup' ? $Request.Body.CustomGroup : $Request.Body.AssignTo
    $ExcludeGroup = $Request.Body.excludeGroup
    # Group ids from the deploy drawer's single-tenant picker. CustomGroup/excludeGroup still
    # carry the display names for logging and as a fallback if the ids are ever dropped.
    $GroupIds = @($Request.Body.GroupIds | Where-Object { $_ })
    $ExcludeGroupIds = @($Request.Body.ExcludeGroupIds | Where-Object { $_ })
    $AppTemplatePath = Join-Path $env:CIPPRootPath "AddMSPApp\$RmmName.app.json"
    $AppTemplateJson = Get-Content -LiteralPath $AppTemplatePath -Raw

    $Tenants = Resolve-CippBulkSelectedTenant -Request $Request -SelectedTenants $Request.Body.selectedTenants
    $SuccessCount = 0
    $ErrorCount = 0
    $Results = foreach ($Tenant in $Tenants) {
        $intuneBody = $AppTemplateJson | ConvertFrom-Json
        $intuneBody.displayName = $RMMApp.DisplayName

        # Build the install/uninstall command lines for this tenant. Get-CIPPMSPAppInstallCommand
        # resolves each param whether it is a per-tenant keyed value (interactive deploy) or a
        # flat value / %CIPP variable% (Application Template deploy).
        $CommandResult = Get-CIPPMSPAppInstallCommand -RmmName $RmmName -Params $RMMApp.params -Tenant $Tenant -PackageName $RMMApp.PackageName
        $intuneBody.installCommandLine = $CommandResult.InstallCommandLine
        $intuneBody.UninstallCommandLine = $CommandResult.UninstallCommandLine
        if ($CommandResult.DetectionScriptContent) {
            $intuneBody.detectionRules[0].scriptContent = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($CommandResult.DetectionScriptContent))
        }


        try {
            # All Tenants has no values of its own: the upload builds the body for each tenant from params.
            $AllTenants = $Tenant.customerId -eq 'AllTenants'
            if ($AllTenants) { $intuneBody = $null }
            $CompleteObject = [PSCustomObject]@{
                tenant          = $Tenant.defaultDomainName
                ApplicationName = $RMMApp.DisplayName
                cmdLine         = $CommandResult.InstallCommandLine
                params          = $AllTenants ? $RMMApp.params : $null
                PackageName     = $RMMApp.PackageName
                assignTo        = $AssignTo
                excludeGroup    = $ExcludeGroup
                GroupIds        = $GroupIds
                ExcludeGroupIds = $ExcludeGroupIds
                AlsoAvailable   = $Request.Body.AlsoAvailable
                IntuneBody      = $intuneBody
                type            = 'MSPApp'
                MSPAppName      = $RMMApp.RMMName.value
            } | ConvertTo-Json -Depth 15
            $Table = Get-CippTable -tablename 'apps'
            $Table.Force = $true
            Add-CIPPAzDataTableEntity @Table -Entity @{
                JSON         = "$CompleteObject"
                RowKey       = "$((New-Guid).GUID)"
                PartitionKey = 'apps'
                status       = 'Not Deployed yet'
            }
            $SuccessCount++
            "Successfully added MSP App for $($Tenant.defaultDomainName) to queue. "
            Write-LogMessage -headers $Headers -API $APIName -tenant $Tenant.defaultDomainName -message "MSP Application $($RMMApp.DisplayName) added to queue" -Sev 'Info'
        } catch {
            $ErrorCount++
            Write-LogMessage -headers $Headers -API $APIName -tenant $Tenant.defaultDomainName -message "Failed to add MSP Application $($RMMApp.DisplayName) to queue" -Sev 'Error'
            "Failed to add MSP app for $($Tenant.defaultDomainName) to queue"
        }
    }

    $StatusCode = [HttpStatusCode]::OK
    if ($ErrorCount -gt 0 -and $SuccessCount -eq 0) {
        $StatusCode = [HttpStatusCode]::InternalServerError
    } elseif ($ErrorCount -gt 0) {
        $StatusCode = [HttpStatusCode]::MultiStatus
    }

    $body = [PSCustomObject]@{'Results' = $Results }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $body
        })

}
