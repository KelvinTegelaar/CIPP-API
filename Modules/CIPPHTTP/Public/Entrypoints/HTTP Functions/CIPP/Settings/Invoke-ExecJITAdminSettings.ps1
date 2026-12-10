function Invoke-ExecJITAdminSettings {
    <#
    .FUNCTIONALITY
        Entrypoint, AnyTenant
    .ROLE
        CIPP.AppSettings.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $StatusCode = [HttpStatusCode]::OK

    try {
        $Table = Get-CIPPTable -TableName Config
        $Filter = "PartitionKey eq 'JITAdminSettings' and RowKey eq 'JITAdminSettings'"
        $JITAdminConfig = Get-CIPPAzDataTableEntity @Table -Filter $Filter

        if (-not $JITAdminConfig) {
            $JITAdminConfig = [pscustomobject]@{
                PartitionKey = 'JITAdminSettings'
                RowKey       = 'JITAdminSettings'
                MaxDuration  = $null  # null means no limit
            }
        }

        $Action = if ($Request.Body.Action) { $Request.Body.Action } else { $Request.Query.Action }

        $Results = switch ($Action) {
            'Get' {
                @{
                    MaxDuration     = $JITAdminConfig.MaxDuration
                    RequireApproval = [bool]$JITAdminConfig.RequireApproval
                    ApprovalRules   = @(foreach ($Rule in @(Get-CIPPJITAdminApprovalRule -Settings $JITAdminConfig)) {
                            @{
                                ApprovalTenants      = @($Rule.ApprovalTenants)
                                ApprovalTriggerRoles = @($Rule.ApprovalTriggerRoles)
                                ApproverRoles        = @(foreach ($Role in $Rule.ApproverRoles) { @{ label = $Role; value = $Role } })
                                RequiredApprovals    = $Rule.RequiredApprovals
                            }
                        })
                }
            }
            'Set' {
                $MaxDuration = $Request.Body.MaxDuration.value
                Write-Information "MAx dur: $($MaxDuration)"
                # Validate ISO 8601 duration format if provided
                if (![string]::IsNullOrWhiteSpace($MaxDuration)) {
                    try {
                        # Test if it's a valid ISO 8601 duration
                        $null = [System.Xml.XmlConvert]::ToTimeSpan($MaxDuration)
                        $JITAdminConfig | Add-Member -NotePropertyName MaxDuration -NotePropertyValue $MaxDuration -Force
                    } catch {
                        $StatusCode = [HttpStatusCode]::BadRequest
                        @{
                            Results = 'Error: Invalid ISO 8601 duration format. Expected format like PT4H, P1D, P4W, etc.'
                        }
                        break
                    }
                } else {
                    # Empty or null means no limit; a saved row has no MaxDuration column, as tables drop nulls
                    $JITAdminConfig | Add-Member -NotePropertyName MaxDuration -NotePropertyValue $null -Force
                }

                # Approval is only changed when the request carries it, so a duration-only save leaves the rules alone
                if ($null -ne $Request.Body.RequireApproval) {
                    $RequireApproval = [bool]$Request.Body.RequireApproval
                    # Ordered approval rules; when several match a request, the one needing the most approvals applies
                    $ApprovalRules = @(foreach ($Rule in @($Request.Body.ApprovalRules)) {
                            @{
                                # Tenants or tenant groups where the rule applies; none selected means every tenant
                                ApprovalTenants      = @(foreach ($Entry in @($Rule.ApprovalTenants)) { if ($Entry.value) { @{ label = $Entry.label; value = $Entry.value; type = $Entry.type } } })
                                # Roles that need approval; none selected means every JIT Admin request
                                ApprovalTriggerRoles = @(foreach ($Role in @($Rule.ApprovalTriggerRoles)) { if ($Role.value) { @{ label = $Role.label; value = $Role.value } } })
                                # CIPP roles whose users can approve requests
                                ApproverRoles        = @(@($Rule.ApproverRoles.value).Where({ $_ }))
                                RequiredApprovals    = [math]::Max(1, ($Rule.RequiredApprovals -as [int]))
                            }
                        })
                    if ($RequireApproval -and $ApprovalRules.Count -eq 0) {
                        $StatusCode = [HttpStatusCode]::BadRequest
                        @{ Results = 'Error: Add at least one approval rule when approval is required.' }
                        break
                    }
                    $MissingApprovers = @(for ($i = 0; $i -lt $ApprovalRules.Count; $i++) { if ($ApprovalRules[$i].ApproverRoles.Count -eq 0) { $i + 1 } })
                    if ($RequireApproval -and $MissingApprovers.Count -gt 0) {
                        $StatusCode = [HttpStatusCode]::BadRequest
                        @{ Results = "Error: Select at least one approver role in rule $($MissingApprovers -join ', ')." }
                        break
                    }
                    $JITAdminConfig | Add-Member -NotePropertyName RequireApproval -NotePropertyValue $RequireApproval -Force
                    $JITAdminConfig | Add-Member -NotePropertyName ApprovalRules -NotePropertyValue ([string](ConvertTo-Json -InputObject $ApprovalRules -Depth 5 -Compress)) -Force
                }

                $JITAdminConfig.PartitionKey = 'JITAdminSettings'
                $JITAdminConfig.RowKey = 'JITAdminSettings'

                Add-CIPPAzDataTableEntity @Table -Entity $JITAdminConfig -Force | Out-Null

                $DurationMessage = if ($JITAdminConfig.MaxDuration) {
                    "Successfully set JIT Admin maximum duration to $($JITAdminConfig.MaxDuration)"
                } else {
                    'Successfully removed JIT Admin maximum duration limit'
                }
                $ApprovalMessage = if ($null -eq $Request.Body.RequireApproval) {
                    'approval unchanged'
                } elseif ($JITAdminConfig.RequireApproval) {
                    "approval required by $($ApprovalRules.Count) rule(s): $(@(foreach ($Rule in $ApprovalRules) { "$($Rule.RequiredApprovals) from $($Rule.ApproverRoles -join ', ') in $(if ($Rule.ApprovalTenants.Count -gt 0) { "$($Rule.ApprovalTenants.Count) tenant selection(s)" } else { 'all tenants' })" }) -join '; ')"
                } else {
                    'approval not required'
                }
                $Message = "$DurationMessage; $ApprovalMessage"

                Write-LogMessage -headers $Headers -API $APIName -message $Message -Sev 'Info'

                @{
                    Results = $Message
                }
            }
            default {
                $StatusCode = [HttpStatusCode]::BadRequest
                @{
                    Results = 'Error: Invalid action. Use Get or Set.'
                }
            }
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $StatusCode = [HttpStatusCode]::InternalServerError
        $Results = @{
            Results = "Error: $($ErrorMessage.NormalizedError)"
        }
        Write-LogMessage -headers $Headers -API $APIName -message "Failed to process JIT Admin settings: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Results
        })
}
