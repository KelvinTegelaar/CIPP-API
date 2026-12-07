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
        String result message describing what happened (Created / Updated / Skipped / Failed ...).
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

    $PolicyAction = $null
    $RuleActions = $null
    try {
        $PolicyParams = ConvertTo-CIPPDlpPolicyParams -Source $Template -ErrorAction Stop
        # Pull the location fields too so re-deploys can diff against what the policy already has.
        $ExistingPolicies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpCompliancePolicy' -cmdParams @{ IncludeExtendedProperties = $true } -Compliance -ErrorAction Stop

        $ExistingPolicy = $ExistingPolicies | Where-Object { $_.Name -eq $PolicyName } | Select-Object -First 1
        if ($ExistingPolicy -and $ExistingPolicy.IsDefault) {
            $msg = "DLP compliance policy '$PolicyName' is a Microsoft built-in and cannot be modified — skipping in $TenantFilter."
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $msg -sev Warning
            return $msg
        }
        $ExistingRules = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpComplianceRule' -Compliance -ErrorAction Stop
        $ExistingParams = if ($ExistingPolicy) { ConvertTo-CIPPDlpPolicyParams -Source $ExistingPolicy -Reference $PolicyParams -ErrorAction Stop } else { @{} }
        foreach ($key in @('SharePointLocation', 'SharePointLocationException')) {
            $ExistingLocs = @(foreach ($Loc in @($ExistingParams[$key])) { if ($Loc) { $Loc } })
            $DesiredLocs = @(foreach ($Loc in @($PolicyParams[$key])) { if ($Loc) { $Loc } })
            foreach ($Loc in $DesiredLocs) {
                if ($Loc -ne 'All' -and $Loc -notmatch '^https://' -and @($ExistingLocs -eq $Loc).Count -ne @($DesiredLocs -eq $Loc).Count) {
                    throw "The template names the SharePoint site '$Loc' by its title, and the policy has $(@($ExistingLocs -eq $Loc).Count) sites with that title. Save the template again from the policy so it holds the site address."
                }
            }
        }

        # RuleParams may be a single rule object (legacy templates) or an array of rules - a DLP
        # policy can carry several (e.g. low- vs high-volume detection). Normalize to an array.
        $RuleList = @(foreach ($Rule in @($Template.RuleParams)) { if ($Rule) { $Rule } })
        $RulesByName = @{}
        foreach ($Rule in @($ExistingRules)) { if ($Rule.Name) { $RulesByName[[string]$Rule.Name] = $Rule } }
        $TipKeys = @('NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations')
        $RulePlans = [System.Collections.Generic.List[object]]::new()
        $Refusals = [System.Collections.Generic.List[string]]::new()
        $RuleIndex = 0
        foreach ($Rule in $RuleList) {
            $RuleIndex++
            $RuleHash = ConvertTo-CIPPDlpRuleParams -Source $Rule -KeepDefaults
            $BlockEnabled = [string]$RuleHash['BlockAccess'] -eq 'True'
            if (-not $BlockEnabled) { $RuleHash.Remove('BlockAccessScope') }
            $RuleHash['Policy'] = $PolicyName
            $RuleName = if ($RuleHash.ContainsKey('Name') -and -not [string]::IsNullOrWhiteSpace([string]$RuleHash['Name'])) {
                $RuleHash['Name']
            } elseif ($RuleList.Count -gt 1) {
                "$PolicyName Rule $RuleIndex"
            } else {
                "$PolicyName Rule"
            }
            $RuleHash['Name'] = $RuleName

            # DLP rule names are unique tenant-wide, so match on BOTH name and parent policy:
            #  - same name under THIS policy        -> update it (idempotent re-deploy)
            #  - same name under a DIFFERENT policy -> conflict; refuse the deploy before anything is written
            #  - name free                          -> create it
            $ExistingRule = $RulesByName[[string]$RuleName]
            if (-not $ExistingRule) {
                $RulePlans.Add([pscustomobject]@{ Name = $RuleName; Params = $RuleHash; Update = $false; TipFailed = $false })
                continue
            }
            if ($ExistingRule.ParentPolicyName -ne $PolicyName) {
                $Refusals.Add("rule '$RuleName' cannot be created for '$PolicyName' because the name is already used by '$($ExistingRule.ParentPolicyName)'")
                continue
            }
            $LiveRule = ConvertTo-CIPPDlpRuleParams -Source $ExistingRule
            if ($LiveRule.ContainsKey('AdvancedRule') -and -not $RuleHash.ContainsKey('AdvancedRule')) {
                $Refusals.Add("rule '$RuleName' was changed to advanced conditions, which cannot be changed back to the template's simple conditions; delete the rule in Purview and deploy again")
                continue
            }
            foreach ($key in $Fields.ResetWhenUnstated) {
                if ($RuleHash.ContainsKey($key) -or -not $LiveRule.ContainsKey($key)) { continue }
                if ([string]$LiveRule[$key] -eq [string]$Fields.RuleDefaults[$key]) { continue }
                if ($key -eq 'BlockAccessScope' -and -not $BlockEnabled) { continue }
                $RuleHash[$key] = $Fields.RuleDefaults[$key]
            }
            foreach ($key in $TipKeys) {
                if (-not $RuleHash.ContainsKey($key) -and $LiveRule.ContainsKey($key)) { $RuleHash[$key] = $LiveRule[$key] }
            }
            $TipWanted = @(foreach ($key in $TipKeys) { if ($null -ne $RuleHash[$key]) { $key } })
            $TipChanged = @(foreach ($key in $TipKeys) {
                    $DesiredTip = ConvertTo-CIPPComparableString -Value @($RuleHash[$key]) -CaseSensitive
                    $ExistingTip = ConvertTo-CIPPComparableString -Value @($LiveRule[$key]) -CaseSensitive
                    if (-not [StringComparer]::Ordinal.Equals($DesiredTip, $ExistingTip)) { $key }
                })
            foreach ($key in $TipKeys) {
                if ($TipChanged.Count -eq 0 -or $TipWanted.Count -eq 2) { $RuleHash.Remove($key) }
            }
            $RulePlans.Add([pscustomobject]@{ Name = $RuleName; Params = $RuleHash; Update = $true; TipFailed = $TipChanged.Count -gt 0 -and $TipWanted.Count -eq 2 })
        }
        if ($Refusals.Count -gt 0) {
            throw "Nothing was written: $($Refusals -join '; ')."
        }

        if ($ExistingPolicy) {
            # Location params are Add-prefixed on Set (incremental), so re-adding a location the policy
            # already has (e.g. 'All') throws LocationAlreadyExistsException and aborts the entire Set.
            # Diff each location field against the existing policy and only Add what is genuinely new.
            $DeltaParams = @{}
            foreach ($key in $PolicyParams.Keys) {
                if ($key -notin $LocationFields) { $DeltaParams[$key] = $PolicyParams[$key] }
            }
            foreach ($key in $LocationFields) {
                $ExistingLocs = @(foreach ($Loc in @($ExistingParams[$key])) { if ($Loc) { $Loc } })
                $NewLocs = @(foreach ($Loc in @($PolicyParams[$key])) { if ($Loc -and $Loc -notin $ExistingLocs) { $Loc } })
                if ($NewLocs.Count -gt 0) { $DeltaParams[$key] = $NewLocs }
            }
            $SetParams = ConvertTo-CIPPComplianceSetParams -Params $DeltaParams -Identity $PolicyName -AddPrefixFields $LocationFields
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-DlpCompliancePolicy' -cmdParams $SetParams -Compliance -useSystemMailbox $true -ErrorAction Stop
            $PolicyAction = "Updated DLP compliance policy '$PolicyName' in $TenantFilter."
        } else {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-DlpCompliancePolicy' -cmdParams $PolicyParams -Compliance -useSystemMailbox $true -ErrorAction Stop
            $PolicyAction = "Created DLP compliance policy '$PolicyName' in $TenantFilter."
        }

        $RuleActions = [System.Collections.Generic.List[string]]::new()
        $RuleFailed = $false
        foreach ($Plan in $RulePlans) {
            if ($Plan.Update) {
                $SetRuleHash = ConvertTo-CIPPComplianceSetParams -Params $Plan.Params -Identity $Plan.Name
                $SetRuleHash.Remove('Policy') | Out-Null
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-DlpComplianceRule' -cmdParams $SetRuleHash -Compliance -useSystemMailbox $true -ErrorAction Stop
                if ($Plan.TipFailed) {
                    $RuleFailed = $true
                    $RuleActions.Add("updated rule '$($Plan.Name)' except its policy tip, because Microsoft keeps either the tip text or its translations when a rule is changed, not both; delete the rule and deploy again")
                } else {
                    $RuleActions.Add("updated rule '$($Plan.Name)'")
                }
            } else {
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-DlpComplianceRule' -cmdParams $Plan.Params -Compliance -useSystemMailbox $true -ErrorAction Stop
                $RuleActions.Add("created rule '$($Plan.Name)'")
            }
        }

        $Result = if ($RuleActions.Count -gt 0) { "$PolicyAction Rules: $($RuleActions -join '; ')." } else { $PolicyAction }
        if ($RuleFailed) {
            $Result = "Failed to deploy all DLP rules. $Result"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Error
            return $Result
        }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info
        return $Result
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Written = if ($PolicyAction) { " Written before the failure: $PolicyAction $(if ($RuleActions.Count -gt 0) { "Rules: $($RuleActions -join '; ')." } else { 'No rule was written.' })" }
        $msg = "Could not deploy DLP compliance policy '$PolicyName' to $($TenantFilter): $($ErrorMessage.NormalizedError)$Written"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $msg -sev Error -LogData $ErrorMessage
        return $msg
    }
}
