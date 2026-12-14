function Invoke-ExecOffboardUser {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Identity.User.ReadWrite,Identity.PrivilegedUser.ReadWrite
    .DESCRIPTION
        Runs the offboarding wizard: one scheduled offboarding job per user, immediately or at the
        scheduled time, reporting live progress under one job id. Action=Rerun queues an existing
        offboarding task again; Action=RerunStep queues one step of it, reported to the same progress row.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Action = $Request.Query.Action ?? $Request.Body.Action
    if ($Action -in @('Rerun', 'RerunStep')) {
        try {
            # RowKey of the offboarding task to run again
            $TaskId = [string]$Request.Body.TaskId
            if (-not $TaskId) { $FailCode = [HttpStatusCode]::BadRequest; throw 'TaskId is required' }
            $TenantFilter = [string]($Request.Body.tenantFilter.value ?? $Request.Body.tenantFilter)
            $Table = Get-CIPPTable -TableName 'ScheduledTasks'
            $SafeTaskId = $TaskId -replace "'", "''"
            $Task = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'ScheduledTask' and RowKey eq '$SafeTaskId'"
            # Access to tenantFilter was checked on the way in; the task must belong to that tenant.
            if (-not $Task -or $Task.Command -ne 'Invoke-CIPPOffboardingJob' -or [string]$Task.Tenant -ne $TenantFilter) {
                $FailCode = [HttpStatusCode]::NotFound
                throw 'No offboarding task with that id exists in this tenant'
            }
            $Parameters = $Task.Parameters | ConvertFrom-Json
            Assert-CippPrivilegedUserAccess -TenantFilter $TenantFilter -UserId $Parameters.Username

            if ($Action -eq 'Rerun') {
                $Result = Add-CIPPScheduledTask -RunNow -RowKey $TaskId -Headers $Request.Headers
            } else {
                # Zero-based index of the step, as listed in the progress row, to run again
                $StepIndex = $Request.Body.StepIndex -as [int]
                if ($null -eq $StepIndex) { $FailCode = [HttpStatusCode]::BadRequest; throw 'StepIndex is required' }
                # Title of that step, used to name the re-run task
                $StepTitle = [string]$Request.Body.StepTitle
                # A step re-run is its own scheduled task (so it has results and logs of its own) that
                # reports to the original job's progress row.
                $taskObject = [PSCustomObject]@{
                    TenantFilter = $TenantFilter
                    Name         = "Offboarding: $($Parameters.Username) - re-run $(if ($StepTitle) { $StepTitle } else { "step $StepIndex" })"
                    Command      = @{ value = 'Invoke-CIPPOffboardingJob' }
                    Parameters   = [pscustomobject]@{
                        Username     = $Parameters.Username
                        APIName      = 'Scheduled Offboarding'
                        options      = $Parameters.options
                        RunScheduled = $true
                        DeploymentId = $Parameters.DeploymentId
                        StepIndexes  = @($StepIndex)
                        # The offboarding this step belongs to, which holds state shared between its
                        # steps (the OneDrive copy the licence step waits for).
                        OffboardingTaskId = [string]($Parameters.OffboardingTaskId ?? $TaskId)
                    }
                    Reference    = $Task.Reference
                }
                $Result = Add-CIPPScheduledTask -Task $taskObject -hidden $false -RunNow -Headers $Request.Headers
            }
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::OK
                    Body       = @{ Results = $Result }
                })
        } catch {
            return ([HttpResponseContext]@{
                    StatusCode = $FailCode ?? (Get-CippErrorStatusCode -ErrorRecord $_)
                    Body       = @{ Results = "Failed to queue the re-run: $($_.Exception.Message)" }
                })
        }
    }

    $Validation = Test-CIPPOffboardingRequest -Body $Request.Body
    if (-not $Validation.IsValid) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = [pscustomobject]@{ Results = @($Validation.Errors) }
            })
    }

    # Licences to assign during offboarding, as { label, value = skuId }; Remove licences leaves them assigned
    $InvalidSkus = @(@($Request.Body.AddLicenses.value).Where({ $_ -and [string]$_ -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' }))
    if ($InvalidSkus.Count -gt 0) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = [pscustomobject]@{ Results = @("These licences are not valid licence ids: $($InvalidSkus -join ', ')") }
            })
    }

    $AllUsers = $Validation.Users
    $TenantFilter = $Validation.TenantFilter
    $OffboardingOptions = $Request.Body | Select-Object * -ExcludeProperty user, tenantFilter, Scheduled

    try {
        $Refused = @(Assert-CippPrivilegedUserAccess -TenantFilter $TenantFilter -UserId @($AllUsers) -PassThru)
    } catch {
        return ([HttpResponseContext]@{
                StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
                Body       = [pscustomobject]@{ Results = @($_.Exception.Message) }
            })
    }
    # Privileged users are reported and left out; everyone else is still offboarded.
    $RefusedResults = @(foreach ($Username in $Refused) { "Skipped $Username`: they hold a privileged admin role. Managing privileged users needs the Identity.PrivilegedUser.ReadWrite permission." })
    $RequestedCount = @($AllUsers).Count
    if ($Refused.Count -eq $RequestedCount) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::Forbidden
                Body       = [pscustomobject]@{ Results = $RefusedResults }
            })
    }
    $AllUsers = @(@($AllUsers).Where({ $Refused -notcontains $_ }))

    # One live-progress job per wizard run with a queued row per user: the wizard polls it when
    # running now, and the task page shows it for any job. Progress is a nice-to-have, so failing to
    # create the rows must not stop the offboarding itself.
    $DeploymentId = $null
    try {
        $DeploymentId = New-CIPPAsyncDeployment -Names $AllUsers -Source 'Offboarding' -TenantFilter $TenantFilter
    } catch {
        Write-LogMessage -headers $Request.Headers -API $Request.Params.CIPPEndpoint -tenant $TenantFilter -message "Could not create the offboarding progress rows: $($_.Exception.Message)" -sev Warning
    }

    $Failed = 0
    $Results = foreach ($username in $AllUsers) {
        try {
            $Headers = $Request.Headers
            $taskObject = [PSCustomObject]@{
                TenantFilter  = $TenantFilter
                Name          = "Offboarding: $Username"
                Command       = @{
                    value = 'Invoke-CIPPOffboardingJob'
                }
                Parameters    = [pscustomobject]@{
                    Username     = $Username
                    APIName      = 'Scheduled Offboarding'
                    options      = $OffboardingOptions
                    RunScheduled = $true
                    DeploymentId = $DeploymentId
                }
                PostExecution = @{
                    Webhook = [bool]$Request.Body.PostExecution.webhook
                    Email   = [bool]$Request.Body.PostExecution.email
                    PSA     = [bool]$Request.Body.PostExecution.psa
                    Push    = [bool]$Request.Body.PostExecution.push
                }
                Reference     = $Request.Body.reference
                PsaTicketId   = $Request.Body.PsaTicketId
            }
            $Params = @{
                Task    = $taskObject
                hidden  = $false
                Headers = $Headers
            }
            if ($Request.Body.Scheduled.enabled) {
                $taskObject | Add-Member -NotePropertyName ScheduledTime -NotePropertyValue $Request.Body.Scheduled.date
            } else {
                $Params.RunNow = $true
            }
            Add-CIPPScheduledTask @Params
        } catch {
            $Failed++
            $_.Exception.message
        }
    }
    $StatusCode = Get-CippBulkStatusCode -Total $RequestedCount -Failed ($Failed + $Refused.Count)
    $body = [pscustomobject]@{'Results' = @($RefusedResults) + @($Results) }
    if ($DeploymentId -and -not $Request.Body.Scheduled.enabled) {
        # Only a run-now job is worth polling straight away; a scheduled one is watched from its task page.
        $body | Add-Member -NotePropertyName DeploymentId -NotePropertyValue $DeploymentId
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })

}
