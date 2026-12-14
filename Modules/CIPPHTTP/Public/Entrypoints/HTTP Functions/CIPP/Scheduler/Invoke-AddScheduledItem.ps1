function Invoke-AddScheduledItem {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.Scheduler.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $DisallowDuplicateName = $Request.Query.DisallowDuplicateName ?? $Request.Body.DisallowDuplicateName

    $HeaderProperties = @('x-ms-client-principal', 'x-ms-client-principal-id', 'x-ms-client-principal-name', 'x-forwarded-for')
    $Headers = $Request.Headers | Select-Object -Property $HeaderProperties -ErrorAction SilentlyContinue

    $Table = Get-CIPPTable -TableName 'ScheduledTasks'

    if ($Request.Body.RowKey) {
        $Filter = "PartitionKey eq 'ScheduledTask' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Body.RowKey)'"
        $ExistingTask = (Get-CIPPAzDataTableEntity @Table -Filter $Filter)
        if ($ExistingTask -and -not (Test-CippTenantInScope -Tenant $ExistingTask.Tenant)) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Forbidden
                    Body       = @{ Results = 'Access to this scheduled task is not allowed' }
                })
        }
    }

    if ($null -eq $Request.Query.hidden) {
        if ($ExistingTask -and $null -ne $ExistingTask.Hidden) {
            $hidden = [bool]$ExistingTask.Hidden
        } else {
            $hidden = $false
        }
    } else {
        $hidden = $true
    }

    if ($ExistingTask -and $Request.Body.RunNow -eq $true) {
        if ([string]::IsNullOrWhiteSpace($ExistingTask.Tenant)) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::BadRequest
                    Body       = @{ Results = 'This task has no tenant, so it cannot run. Edit the task and choose a tenant, a tenant group or All Tenants.' }
                })
        }
        # Clear ExecutedTime so the one-time task rerun guard in Push-ExecScheduledCommand does not block re-execution
        $null = Update-AzDataTableEntity -Force @Table -Entity @{
            PartitionKey = $ExistingTask.PartitionKey
            RowKey       = $ExistingTask.RowKey
            ExecutedTime = ''
        }
        $Result = Add-CIPPScheduledTask -RowKey $Request.Body.RowKey -RunNow -Headers $Headers
    } else {
        # The command the task runs: one the scheduler offers, a CIPP alert or the report builder report.
        $RequestedCommand = [string]($Request.Body.Command.value ?? $Request.Body.Command)
        $Command = if ($RequestedCommand) { Resolve-CIPPCommand -Name $RequestedCommand }
        $Schedulable = $false
        if ($Command.ModuleName -eq 'CIPPAlerts') {
            $Schedulable = $Command.Name -match '^Get-CIPPAlert\w+$'
        } elseif ($Command.ModuleName -eq 'CIPPCore') {
            $Source = (Get-Item -LiteralPath "function:$($Command.Name)" -ErrorAction SilentlyContinue).ScriptBlock.Ast.Extent.Text
            $ParseErrors = $null
            $Definition = if ($Source) { [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$ParseErrors).EndBlock.Statements[0] }
            if ($Definition -is [System.Management.Automation.Language.FunctionDefinitionAst] -and -not $ParseErrors) {
                $Schedulable = $Command.Name -eq 'Push-ExecGenerateReportBuilderReport' -or $Definition.GetHelpContent().Functionality -notmatch 'Internal|Entrypoint'
            }
        }
        if (-not $Schedulable -or $Command.Name -in (Get-CIPPSchedulerBlockedCommands)) {
            Write-LogMessage -headers $Headers -API 'ScheduledTask' -message "Refused to schedule command: $RequestedCommand" -Sev 'Warning'
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::BadRequest
                    Body       = @{ Results = "The command '$RequestedCommand' cannot be saved as a scheduled task. A task CIPP created for its own jobs can still be run now or deleted." }
                })
        }
        if ($Command.Name -eq 'New-CIPPTemplateRun') {
            try {
                Assert-CippTenantAccess -Request $Request -TenantFilter $Request.Body.TenantFilter -RequiredPermission 'CIPP.TemplateLibrary.ReadWrite'
            } catch {
                return ([HttpResponseContext]@{
                        StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                        Body       = @{ Results = "A template library needs the Template Library permission as well as the Scheduler permission. $($_.Exception.Message)" }
                    })
            }
            # Community repository a template library imports from, as picked on the Template Library page
            $TemplateRepo = $Request.Body.Parameters.TemplateSettings.templateRepo
            if ($TemplateRepo -and ($TemplateRepo.value -isnot [string] -or -not (Test-CIPPCommunityRepo -FullName $TemplateRepo.value))) {
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::BadRequest
                        Body       = @{ Results = "The repository '$($TemplateRepo.value)' is not one of this instance's community repositories. Add it on the Catalog page first, then pick it for the template library." }
                    })
            }
        }
        $ScheduledTask = @{
            Task                  = $Request.Body
            Headers               = $Headers
            Hidden                = $hidden
            DisallowDuplicateName = $DisallowDuplicateName
            DesiredStartTime      = $Request.Body.DesiredStartTime
        }
        if ($Request.Body.RunNow -eq $true) {
            $ScheduledTask.RunNow = $true
        }
        $Result = Add-CIPPScheduledTask @ScheduledTask
    }
    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = @{ Results = $Result }
        })
}
