function Set-CIPPDlpCompliancePolicy {
    <#
    .SYNOPSIS
        Deploy or update a single DLP compliance policy (+ optional rule) in a tenant from a template object.
    .DESCRIPTION
        Single source of truth for deploying DLP compliance policies. Both the HTTP deploy endpoint
        (Invoke-AddDlpCompliancePolicy) and the standard (Invoke-CIPPStandardDlpCompliancePolicyTemplate)
        call into this so the deploy logic, allowlists, location normalization, Set-vs-New decision, and
        built-in skip behavior all live in one place.
    .PARAMETER TenantFilter
        Target tenant (defaultDomainName or customerId).
    .PARAMETER Template
        Source template object — typically the JSON from a stored template or a PowerShellCommand body,
        already parsed with ConvertFrom-Json.
    .PARAMETER APIName
        Caller's API name, used for log messages.
    .PARAMETER Headers
        Optional request headers, used for log messages on HTTP-driven calls.
    .OUTPUTS
        String result message describing what happened (Created / Updated / Skipped / Failed ...). Only a policy or rule
        that differs from the template is written. A template marked CompleteSnapshot also clears the settings and
        removes the locations it does not have (a Teams or device location or exception list it does not hold at all is
        reported, never removed), and reports a rule it does not have, or a setting it cannot copy, as a
        failure without deleting or clearing it. A recipient condition it clears is read back once after the rule write.
        A template that states a Copilot location which cannot be read for the tenant (it does not parse, or a variable
        is left in it or stands for all of it), or whose Copilot location or enforcement plane differs from an existing
        policy's, is refused before anything is written.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $TenantFilter,
        [Parameter(Mandatory)] $Template,
        [Parameter(Mandatory)] [string] $APIName,
        $Headers
    )

    # Allowlists come from the single shared source so deploy, template creation, and drift comparison
    # never diverge. Priority is excluded there (per-tenant), and rules carry no 'Mode' (policy-level).
    $Fields = Get-CIPPDlpComplianceFieldList
    $LocationFields = $Fields.Location

    $PolicyName = $Template.Name
    $Complete = $Template.CompleteSnapshot -is [bool] -and $Template.CompleteSnapshot

    $PolicyAction = $null
    $RuleActions = $null
    $RulesWritten = 0
    try {
        $StatedLocations = $Template.Locations
        $Template = Resolve-CIPPDlpTemplate -Template $Template -TenantFilter $TenantFilter
        $PolicyName = $Template.Name
        $PolicyParams = ConvertTo-CIPPDlpPolicyParams -Source $Template -ErrorAction Stop
        $NotClearedKeys = @(if (-not $Complete -or -not $PolicyParams.ContainsKey('EndpointDlpLocation')) { $Fields.StatedOnly })
        $LocationsText = @(foreach ($Value in @($StatedLocations, $Template.Locations)) { if ($Value -is [string]) { $Value } elseif ($null -ne $Value) { [CIPP.CippJson]::ToJson($Value, 10) ?? (ConvertTo-Json -InputObject $Value -Depth 10 -Compress) } }) -join ' '
        $NamesCopilot = @(foreach ($Name in $Fields.CopilotLocationNames) { if ($LocationsText.Contains($Name, [StringComparison]::OrdinalIgnoreCase)) { $Name } }).Count -gt 0
        $Unread = -not $PolicyParams.ContainsKey('Locations') -and ($NamesCopilot -or "$($Template.Locations)" -match '^\s*%[^%\s"]+%\s*$')
        if ($Unread -or "$($PolicyParams['Locations'])" -match '%[^%\s"]+%') {
            throw [System.ArgumentException]::new('Nothing was written: the template''s Copilot location could not be read for this tenant. Check the template and its variables.')
        }
        # Pull the location fields too so re-deploys can diff against what the policy already has.
        $ExistingPolicies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpCompliancePolicy' -cmdParams @{ IncludeExtendedProperties = $true } -Compliance -ErrorAction Stop

        $ExistingPolicy = $ExistingPolicies | Where-Object { $_.Name -eq $PolicyName } | Select-Object -First 1
        if ($ExistingPolicy -and $ExistingPolicy.IsDefault) {
            $msg = "DLP compliance policy '$PolicyName' is a Microsoft built-in and cannot be modified — skipping in $TenantFilter."
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $msg -sev Warning
            return $msg
        }
        $ExistingRules = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpComplianceRule' -Compliance -ErrorAction Stop
        $ByAddress = $Complete -or ($Template.ScopeByAddressHash -is [string] -and $Template.ScopeByAddressHash -eq (Get-CIPPDlpScopeStamp -Template $Template))
        $ExistingParams = if ($ExistingPolicy) { ConvertTo-CIPPDlpPolicyParams -Source $ExistingPolicy -Reference $PolicyParams -ByAddress:$ByAddress -ErrorAction Stop } else { @{} }
        $Refusals = [System.Collections.Generic.List[string]]::new()
        foreach ($key in @('SharePointLocation', 'SharePointLocationException', 'OneDriveLocation', 'OneDriveLocationException')) {
            $ExistingLocs = @(foreach ($Loc in @($ExistingParams[$key])) { if ($Loc) { $Loc } })
            $DesiredLocs = @(foreach ($Loc in @($PolicyParams[$key])) { if ($Loc) { $Loc } })
            $SharePoint = $key -like 'SharePoint*'
            foreach ($Loc in $DesiredLocs) {
                if ($SharePoint -and $Loc -ne 'All' -and $Loc -notmatch '^https://' -and @($ExistingLocs -eq $Loc).Count -ne @($DesiredLocs -eq $Loc).Count) {
                    throw "The template names the SharePoint site '$Loc' by its title, and the policy has $(@($ExistingLocs -eq $Loc).Count) sites with that title. Save the template again from the policy so it holds the site address."
                }
            }
            if ($Complete) {
                foreach ($Loc in $ExistingLocs) {
                    if ($Loc -ne 'All' -and $Loc -notmatch '^https://' -and $Loc -notin $DesiredLocs) {
                        $Refusals.Add("Purview returned the $(if ($SharePoint) { 'SharePoint site' } else { 'OneDrive account' }) '$Loc' without its site address, so it cannot be safely removed")
                    }
                }
            }
        }

        $PolicyRules = @(foreach ($Rule in @($ExistingRules)) { if ($Rule.ParentPolicyName -eq $PolicyName -and $Rule.Mode -ne 'PendingDeletion') { $Rule } })
        $DriftByScope = @{}
        $Uncopied = [System.Collections.Generic.List[string]]::new()
        if ($ExistingPolicy) {
            $Comparison = Compare-CIPPDlpCompliancePolicy -TenantFilter $TenantFilter -Template $Template -LivePolicy $ExistingPolicy -LiveRules $PolicyRules -TemplateResolved -ErrorAction Stop
            if ($Comparison.State -eq 'PendingDeletion') { $Refusals.Add("the policy is pending deletion in $TenantFilter") }
            if ($Comparison.LocationRefusal) { $Refusals.Add($Comparison.LocationRefusal) }
            foreach ($Difference in @($Comparison.Differences)) {
                if (-not $DriftByScope.ContainsKey($Difference.Scope)) { $DriftByScope[$Difference.Scope] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase) }
                $null = $DriftByScope[$Difference.Scope].Add($Difference.Field)
                $Carried = if ($Difference.Scope -eq 'Policy') { $Fields.PolicyLookup.Contains($Difference.Field) } else { $Fields.RuleLookup.Contains($Difference.Field) }
                $NotCleared = $Difference.Scope -ne 'Policy' -and $Difference.Field -in $NotClearedKeys -and $null -eq $Difference.Expected
                $Field = $Difference.Field -replace ' \(.*\)$'
                $Kept = $Difference.Scope -eq 'Policy' -and $Fields.BindingWorkloads.Contains($Field -replace 'Exception$') -and -not $PolicyParams.ContainsKey($Field)
                if ($Complete -and $Difference.Field -ne '(entire rule)' -and ($Fields.CaptureNotCarried.Contains($Difference.Field) -or -not $Carried -or $NotCleared -or $Kept)) {
                    $Where = if ($Difference.Scope -eq 'Policy') { 'the live policy' } else { "the live rule $($Difference.Scope.Substring(5))" }
                    $Uncopied.Add("$Field is set on $Where and CIPP $(if ($Kept) { 'does not remove it' } elseif ($NotCleared) { 'does not clear it' } else { 'cannot copy or clear it' })")
                }
            }
        }

        # RuleParams may be a single rule object (legacy templates) or an array of rules - a DLP
        # policy can carry several (e.g. low- vs high-volume detection). Normalize to an array.
        $RuleList = @(foreach ($Rule in @($Template.RuleParams)) { if ($Rule) { $Rule } })
        $RulesByName = @{}
        foreach ($Rule in @($ExistingRules)) { if ($Rule.Name) { $RulesByName[[string]$Rule.Name] = $Rule } }
        $TemplateRuleNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $TipKeys = @('NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations')
        $RulePlans = [System.Collections.Generic.List[object]]::new()
        $RuleIndex = 0
        foreach ($Rule in $RuleList) {
            $RuleIndex++
            $RuleHash = ConvertTo-CIPPDlpRuleParams -Source $Rule -KeepDefaults -Copilot:$PolicyParams.ContainsKey('Locations')
            $RuleHash['Policy'] = $PolicyName
            $RuleName = if ($RuleHash.ContainsKey('Name') -and -not [string]::IsNullOrWhiteSpace([string]$RuleHash['Name'])) {
                $RuleHash['Name']
            } elseif ($RuleList.Count -gt 1) {
                "$PolicyName Rule $RuleIndex"
            } else {
                "$PolicyName Rule"
            }
            $RuleHash['Name'] = $RuleName
            $null = $TemplateRuleNames.Add([string]$RuleName)

            # DLP rule names are unique tenant-wide, so match on BOTH name and parent policy:
            #  - same name under THIS policy        -> update it (idempotent re-deploy)
            #  - same name under a DIFFERENT policy -> conflict; refuse the deploy before anything is written
            #  - name free                          -> create it
            $ExistingRule = $RulesByName[[string]$RuleName]
            $LiveRule = $null
            $Drift = $DriftByScope["Rule '$RuleName'"]
            if ($ExistingRule) {
                if ($ExistingRule.Mode -eq 'PendingDeletion') {
                    $Refusals.Add("rule '$RuleName' is pending deletion in $TenantFilter")
                    continue
                }
                if ($ExistingRule.ParentPolicyName -ne $PolicyName) {
                    $Refusals.Add("rule '$RuleName' cannot be created for '$PolicyName' because the name is already used by '$($ExistingRule.ParentPolicyName)'")
                    continue
                }
                $LiveRule = ConvertTo-CIPPDlpRuleParams -Source $ExistingRule -Copilot:$PolicyParams.ContainsKey('Locations')
                if ($LiveRule.ContainsKey('AdvancedRule') -and -not $RuleHash.ContainsKey('AdvancedRule')) {
                    $Refusals.Add("rule '$RuleName' was changed to advanced conditions, which cannot be changed back to the template's simple conditions; delete the rule in Purview and deploy again")
                    continue
                }
                foreach ($key in $Fields.ResetWhenUnstated) {
                    if ($RuleHash.ContainsKey($key) -or -not $LiveRule.ContainsKey($key)) { continue }
                    if ([string]$LiveRule[$key] -eq [string]$Fields.RuleDefaults[$key] -and @(foreach ($Item in @($LiveRule[$key])) { if ($Item -is [System.Management.Automation.PSCustomObject] -or $Item -is [System.Collections.IDictionary]) { $Item } }).Count -eq 0) { continue }
                    $RuleHash[$key] = $Fields.RuleDefaults[$key]
                }
                foreach ($key in @($LiveRule.Keys)) {
                    if ($RuleHash.ContainsKey($key)) { continue }
                    if (-not $Complete) {
                        if ($key -in $TipKeys) { $RuleHash[$key] = $LiveRule[$key] }
                        continue
                    }
                    if ($Fields.CaptureNotCarried.Contains($key) -or $key -in $NotClearedKeys -or ($RuleHash.ContainsKey('AdvancedRule') -and $key -in $Fields.RuleConditions)) { continue }
                    if ($key -eq 'GenerateAlert' -and $Drift -and $Drift.Contains('AlertProperties')) { continue }
                    if ([string]$LiveRule[$key] -eq [string]$Fields.RuleDefaults[$key] -and @(foreach ($Item in @($LiveRule[$key])) { if ($Item -is [System.Management.Automation.PSCustomObject] -or $Item -is [System.Collections.IDictionary]) { $Item } }).Count -eq 0) { continue }
                    $RuleHash[$key] = $Fields.RuleClearing[$key].ClearWith
                }
                $RecipientClears = @(foreach ($Key in $Fields.RuleClearsRequiringCondition) {
                        if ($RuleHash.ContainsKey($Key) -and $null -eq $RuleHash[$Key]) { $Key }
                    })
                if ($RecipientClears.Count -gt 0) {
                    $HasKeptCondition = $false
                    foreach ($Condition in $Fields.RuleConditions) {
                        $ConditionValue = $RuleHash[$Condition]
                        if ($null -eq $ConditionValue -or @($ConditionValue).Count -eq 0) { continue }
                        if ($Fields.RuleDefaults.ContainsKey($Condition) -and [string]$ConditionValue -eq [string]$Fields.RuleDefaults[$Condition]) { continue }
                        $HasKeptCondition = $true
                        break
                    }
                    if (-not $HasKeptCondition) {
                        $Refusals.Add("Purview may ignore clearing $($RecipientClears -join ', ') on rule '$RuleName' unless the template restates another condition")
                    }
                }
            }
            foreach ($Parent in $Fields.RuleClearing.Keys) {
                if ((-not $Complete -and $Parent -ne 'BlockAccess') -or -not $Fields.RuleClearing[$Parent].Dependents) { continue }
                $ParentValue = "$($RuleHash[$Parent])"
                $ParentEnabled = if ($Parent -eq 'BlockAccess') { $ParentValue -eq 'True' } else { $ParentValue -notin @('', 'False') }
                if ($ParentEnabled) { continue }
                foreach ($Dependent in $Fields.RuleClearing[$Parent].Dependents) { $RuleHash.Remove($Dependent) }
            }
            if (-not $ExistingRule) {
                $RulePlans.Add([pscustomobject]@{ Name = $RuleName; Params = $RuleHash; Update = $false; Write = $true; TipFailed = $false })
                continue
            }
            $TipWanted = @(foreach ($key in $TipKeys) { if ($null -ne $RuleHash[$key]) { $key } })
            $TipChanged = @(foreach ($key in $TipKeys) {
                    $DesiredTip = ConvertTo-CIPPComparableString -Value @($RuleHash[$key]) -CaseSensitive
                    $ExistingTip = ConvertTo-CIPPComparableString -Value @($LiveRule[$key]) -CaseSensitive
                    if (-not [StringComparer]::Ordinal.Equals($DesiredTip, $ExistingTip)) { $key }
                })
            foreach ($key in $TipKeys) {
                if ($TipChanged.Count -eq 0 -or $TipWanted.Count -eq 2 -or ($TipWanted.Count -eq 1 -and $key -notin $TipWanted) -or ($TipWanted.Count -eq 0 -and $key -eq $TipKeys[1] -and $RuleHash.ContainsKey($TipKeys[0]))) { $RuleHash.Remove($key) }
            }
            $Changes = @(foreach ($key in $RuleHash.Keys) { if ($Drift -and $Drift.Contains($key)) { $key } })
            $TipSent = @(foreach ($key in $TipKeys) { if ($RuleHash.ContainsKey($key) -and $Drift -and ($Drift.Contains($TipKeys[0]) -or $Drift.Contains($TipKeys[1]))) { $key } })
            $RulePlans.Add([pscustomobject]@{ Name = $RuleName; Params = $RuleHash; Update = $true; Write = $Changes.Count -gt 0 -or $TipSent.Count -gt 0; TipFailed = $TipChanged.Count -gt 0 -and $TipWanted.Count -eq 2; RecipientClears = $RecipientClears })
        }
        if ($Complete -and $ExistingPolicy) {
            $TemplateLocations = @(foreach ($key in $LocationFields) { if ($key -notlike '*Exception' -and $PolicyParams.ContainsKey($key)) { $key } })
            $LiveLocations = @(foreach ($key in $LocationFields) { if ($key -notlike '*Exception' -and -not $Fields.CaptureNotCarried.Contains($key) -and -not $Fields.BindingWorkloads.Contains($key) -and $ExistingParams.ContainsKey($key)) { $key } })
            if ($TemplateLocations.Count -eq 0 -and $LiveLocations.Count -gt 0) { $Refusals.Add('the template has no location, so repairing the policy would remove every location it covers') }
        }
        if ($Refusals.Count -gt 0) {
            throw "Nothing was written: $($Refusals -join '; ')."
        }

        if ($ExistingPolicy) {
            # Location params are Add-prefixed on Set (incremental), so re-adding a location the policy
            # already has (e.g. 'All') throws LocationAlreadyExistsException and aborts the entire Set.
            # Diff each location field against the existing policy: Add what is new, and for a complete template
            # Remove what it lacks in the same call.
            $DeltaParams = @{}
            if ($DriftByScope.ContainsKey('Policy')) {
                foreach ($key in $DriftByScope['Policy']) {
                    if ($key -in $LocationFields) { continue }
                    if ($PolicyParams.ContainsKey($key)) { $DeltaParams[$key] = $PolicyParams[$key] } elseif ($Complete -and $key -ne 'Mode' -and $Fields.PolicyLookup.Contains($key)) { $DeltaParams[$key] = $null }
                }
            }
            foreach ($key in $LocationFields) {
                $ExistingLocs = @(foreach ($Loc in @($ExistingParams[$key])) { if ($Loc) { $Loc } })
                $DesiredLocs = @(foreach ($Loc in @($PolicyParams[$key])) { if ($Loc) { $Loc } })
                $NewLocs = @(foreach ($Loc in $DesiredLocs) { if ($Loc -notin $ExistingLocs) { $Loc } })
                if ($NewLocs.Count -gt 0) { $DeltaParams[$key] = $NewLocs }
                if (-not $Complete -or $Fields.CaptureNotCarried.Contains($key) -or ($Fields.BindingWorkloads.Contains($key -replace 'Exception$') -and -not $PolicyParams.ContainsKey($key))) { continue }
                $RemovedLocs = @(foreach ($Loc in $ExistingLocs) { if ($Loc -notin $DesiredLocs) { $Loc } })
                if ($RemovedLocs.Count -gt 0) { $DeltaParams["Remove$key"] = $RemovedLocs }
            }
            if ($DeltaParams.Count -gt 0) {
                $SetParams = ConvertTo-CIPPComplianceSetParams -Params $DeltaParams -Identity $PolicyName -AddPrefixFields $LocationFields
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-DlpCompliancePolicy' -cmdParams $SetParams -Compliance -useSystemMailbox $true -SkipTextReplacement -ErrorAction Stop
                $PolicyAction = "Updated DLP compliance policy '$PolicyName' in $TenantFilter."
            }
        } else {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-DlpCompliancePolicy' -cmdParams $PolicyParams -Compliance -useSystemMailbox $true -SkipTextReplacement -ErrorAction Stop
            $PolicyAction = "Created DLP compliance policy '$PolicyName' in $TenantFilter."
        }

        $RuleActions = [System.Collections.Generic.List[string]]::new()
        $RuleFailed = $false
        $TipMessage = "because Microsoft keeps either the tip text or its translations when a rule is changed, not both; delete the rule and deploy again"
        foreach ($Plan in $RulePlans) {
            if (-not $Plan.Update) {
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-DlpComplianceRule' -cmdParams $Plan.Params -Compliance -useSystemMailbox $true -SkipTextReplacement -ErrorAction Stop
                $RulesWritten++
                $RuleActions.Add("created rule '$($Plan.Name)'")
                continue
            }
            if ($Plan.Write) {
                $SetRuleHash = ConvertTo-CIPPComplianceSetParams -Params $Plan.Params -Identity $Plan.Name
                $SetRuleHash.Remove('Policy') | Out-Null
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-DlpComplianceRule' -cmdParams $SetRuleHash -Compliance -useSystemMailbox $true -SkipTextReplacement -ErrorAction Stop
                $RulesWritten++
                $ReadBackFailure = $null
                $NotCleared = @(if ($Plan.RecipientClears.Count -gt 0) {
                        try {
                            $ReadBackRule = $null
                            foreach ($Candidate in New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpComplianceRule' -cmdParams @{ Identity = $Plan.Name } -Compliance -SkipTextReplacement -ErrorAction Stop) {
                                if ($Candidate.Name -eq $Plan.Name) { $ReadBackRule = $Candidate; break }
                            }
                            if (-not $ReadBackRule) { throw 'Purview did not return the updated rule.' }
                            $ReadBackParams = ConvertTo-CIPPDlpRuleParams -Source $ReadBackRule -Copilot:$PolicyParams.ContainsKey('Locations') -ErrorAction Stop
                            foreach ($Key in $Plan.RecipientClears) { if ($ReadBackParams.ContainsKey($Key)) { $Key } }
                        } catch {
                            $ReadBackFailure = (Get-CippException -Exception $_).NormalizedError
                        }
                    })
                if ($ReadBackFailure) {
                    $RuleFailed = $true
                    $RuleActions.Add("could not verify clearing $($Plan.RecipientClears -join ', ') on rule '$($Plan.Name)' after Microsoft accepted the update. $ReadBackFailure")
                } elseif ($NotCleared.Count -gt 0) {
                    $RuleFailed = $true
                    $RuleActions.Add("updated rule '$($Plan.Name)' but Purview still showed $($NotCleared -join ', ') when CIPP read it back")
                } elseif ($Plan.TipFailed) {
                    $RuleFailed = $true
                    $RuleActions.Add("updated rule '$($Plan.Name)' except its policy tip, $TipMessage")
                } else {
                    $RuleActions.Add("updated rule '$($Plan.Name)'")
                }
                if ($Plan.TipFailed -and ($ReadBackFailure -or $NotCleared.Count -gt 0)) { $RuleActions.Add("did not update the policy tip of rule '$($Plan.Name)', $TipMessage") }
            } elseif ($Plan.TipFailed) {
                $RuleFailed = $true
                $RuleActions.Add("did not update the policy tip of rule '$($Plan.Name)', $TipMessage")
            }
        }
        if ($Complete) {
            foreach ($Rule in $PolicyRules) {
                if ($TemplateRuleNames.Contains([string]$Rule.Name)) { continue }
                $RuleFailed = $true
                $RuleActions.Add("rule '$($Rule.Name)' is not in the template and was left in place")
            }
        }

        $Summary = if ($PolicyAction) {
            $PolicyAction
        } elseif ($RulesWritten -gt 0) {
            "Updated DLP compliance policy '$PolicyName' in $TenantFilter."
        } elseif ($RuleFailed -or $Uncopied.Count -gt 0) {
            "Nothing was written to DLP compliance policy '$PolicyName' in $TenantFilter."
        } else {
            "DLP compliance policy '$PolicyName' in $TenantFilter already has everything the template sets, so nothing was written."
        }
        $Result = if ($RuleActions.Count -gt 0) { "$Summary Rules: $($RuleActions -join '; ')." } else { $Summary }
        if ($Uncopied.Count -gt 0) { $Result = "$Result Not repaired: $($Uncopied -join '; ')." }
        if ($RuleFailed -or $Uncopied.Count -gt 0) {
            $Result = "$(if ($RuleFailed) { 'Failed to deploy all DLP rules.' } else { 'Failed to repair the DLP policy completely.' }) $Result"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Error
            return $Result
        }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info
        return $Result
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Written = if ($PolicyAction -or $RulesWritten -gt 0) { " Written before the failure: $(if ($PolicyAction) { "$PolicyAction " })$(if ($RuleActions.Count -gt 0) { "Rules: $($RuleActions -join '; ')." } else { 'No rule was written.' })" }
        $msg = "Could not deploy DLP compliance policy '$PolicyName' to $($TenantFilter): $($ErrorMessage.NormalizedError)$Written"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $msg -sev Error -LogData $ErrorMessage
        return $msg
    }
}
