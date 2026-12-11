function ConvertTo-CIPPComparableString {
    <#
    .SYNOPSIS
        Produce an order-independent canonical string for a value, for equality comparison.
    .DESCRIPTION
        Recursively serializes scalars, dictionaries/objects (keys sorted), and arrays (elements sorted)
        into a deterministic string. Two values are equal iff their canonical strings match - independent
        of property order or array order, which is the right semantics for DLP locations and the set of
        sensitive information types (order is not meaningful for matching).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($Value, [switch]$CaseSensitive)

    if ($null -eq $Value) { return 'null' }
    if ($Value -is [string]) { return [CIPP.CippJson]::ToJson($Value) }
    if ($Value -is [bool] -or $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) {
        return [string]$Value
    }
    $Comparer = if ($CaseSensitive) { [StringComparer]::Ordinal } else { [StringComparer]::OrdinalIgnoreCase }
    if ($Value -is [System.Collections.IDictionary]) {
        $Keys = [string[]]@($Value.PSBase.Keys)
        [Array]::Sort($Keys, [StringComparer]::OrdinalIgnoreCase)
        $parts = foreach ($k in $Keys) { [CIPP.CippJson]::ToJson($k) + ':' + (ConvertTo-CIPPComparableString -Value $Value[$k] -CaseSensitive:$CaseSensitive) }
        return '{' + ($parts -join ',') + '}'
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $Names = [string[]]@(foreach ($p in $Value.PSObject.Properties) { $p.Name })
        [Array]::Sort($Names, [StringComparer]::OrdinalIgnoreCase)
        $parts = foreach ($Name in $Names) { [CIPP.CippJson]::ToJson($Name) + ':' + (ConvertTo-CIPPComparableString -Value $Value.$Name -CaseSensitive:$CaseSensitive) }
        return '{' + ($parts -join ',') + '}'
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = [string[]]@(foreach ($item in $Value) { ConvertTo-CIPPComparableString -Value $item -CaseSensitive:$CaseSensitive })
        [Array]::Sort($items, $Comparer)
        return '[' + ($items -join ',') + ']'
    }
    return [CIPP.CippJson]::ToJson([string]$Value)
}

function ConvertTo-CIPPDlpComparableSit {
    <#
    .SYNOPSIS
        Pair a template's sensitive information types with the live rule's for comparison.
    .DESCRIPTION
        Keys are lower-cased and scalar values compared as text; sensitivity labels and other nested values are
        kept whole. Microsoft fills in the classifier type, counts (min 1, max any) and the type's own default
        confidence when they are not sent, and reads a numeric confidence back with its level and a maximum of 100.
        Types are paired by name and counts, so a type named twice in one rule pairs with its own entry. The
        classifier type is compared when the template states it; the confidence level when the template states
        it; each numeric bound when the template states it or states the other bound without a level. Groups are
        paired by name and their types compared the same way.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($Want, $Have)

    $WantList = [System.Collections.Generic.List[object]]::new()
    $HaveList = [System.Collections.Generic.List[object]]::new()
    foreach ($Side in @(@{ Source = $Want; Target = $WantList }, @{ Source = $Have; Target = $HaveList })) {
        foreach ($Entry in @($Side.Source)) {
            if ($null -eq $Entry) { continue }
            if ($Entry -is [System.Collections.IDictionary]) { $Entry = [pscustomobject]$Entry }
            $Clean = [ordered]@{}
            foreach ($Prop in $Entry.PSObject.Properties) {
                $Key = $Prop.Name.ToLowerInvariant()
                $Clean[$Key] = if ($null -eq $Prop.Value -or $Prop.Value -is [string] -or $Prop.Value -is [ValueType]) { [string]$Prop.Value } else { $Prop.Value }
            }
            if ($Clean.Contains('name') -and -not ($Clean.Contains('groups') -or $Clean.Contains('sensitivetypes') -or $Clean.Contains('labels'))) {
                if (-not $Clean.Contains('mincount')) { $Clean['mincount'] = '1' }
                if (-not $Clean.Contains('maxcount')) { $Clean['maxcount'] = '-1' }
            }
            $Side.Target.Add($Clean)
        }
    }

    $WantByKey = @{}
    $WantGroups = $null
    foreach ($Entry in $WantList) {
        if ($Entry.Contains('groups')) { $WantGroups = $Entry; continue }
        if (-not $Entry.Contains('name')) { continue }
        $Key = "$($Entry['name'])|$($Entry['mincount'])|$($Entry['maxcount'])"
        if (-not $WantByKey.ContainsKey($Key)) { $WantByKey[$Key] = [System.Collections.Generic.Queue[object]]::new() }
        $WantByKey[$Key].Enqueue($Entry)
    }
    foreach ($Entry in $HaveList) {
        $Match = $null
        if ($Entry.Contains('groups')) {
            $Match = $WantGroups
        } elseif ($Entry.Contains('name')) {
            $Queue = $WantByKey["$($Entry['name'])|$($Entry['mincount'])|$($Entry['maxcount'])"]
            if ($Queue -and $Queue.Count -gt 0) { $Match = $Queue.Dequeue() }
        }
        if ($null -eq $Match) { continue }
        if (-not $Match.Contains('classifiertype')) { $Entry.Remove('classifiertype') }
        foreach ($Key in @('groups', 'sensitivetypes')) {
            if ($Match.Contains($Key) -and $Entry.Contains($Key)) {
                $Pair = ConvertTo-CIPPDlpComparableSit -Want $Match[$Key] -Have $Entry[$Key]
                $Match[$Key] = $Pair.Want
                $Entry[$Key] = $Pair.Have
            }
        }
        if ($Match.Contains('groups') -or $Match.Contains('sensitivetypes') -or $Match.Contains('labels')) { continue }
        if ($Match.Contains('confidencelevel')) {
            foreach ($Key in @('minconfidence', 'maxconfidence')) { if (-not $Match.Contains($Key)) { $Entry.Remove($Key) } }
        } elseif ($Match.Contains('minconfidence') -or $Match.Contains('maxconfidence')) {
            $Entry.Remove('confidencelevel')
            if (-not $Match.Contains('maxconfidence')) { $Match['maxconfidence'] = '100' }
            if (-not $Match.Contains('minconfidence')) { $Entry.Remove('minconfidence') }
        } else {
            foreach ($Key in @('confidencelevel', 'minconfidence', 'maxconfidence')) { $Entry.Remove($Key) }
        }
    }
    return [pscustomobject]@{ Want = @($WantList); Have = @($HaveList) }
}

function ConvertTo-CIPPDlpComparable {
    <#
    .SYNOPSIS
        Normalize a DLP policy source (template or live policy) + its rules into a comparable param map.
    .DESCRIPTION
        Runs the source through the exact same normalization the deploy path uses - allowlist filtering,
        location normalization, sensitive-information-type conversion (which also strips output-only
        rulePackId), and IncidentReportContent string->array - so a template and the live policy it was
        deployed from collapse to identical structures when nothing has actually drifted.
    .PARAMETER PolicySource
        The policy-level object (a stored template, or a Get-DlpCompliancePolicy result).
    .PARAMETER RuleSource
        The rule collection (template RuleParams, or Get-DlpComplianceRule results).
    .PARAMETER Reference
        The template's normalized policy parameters, when normalizing the live side. Whether it carries a Copilot
        location decides whether the rules' Copilot settings are compared, on both sides alike.
    .PARAMETER ByAddress
        Read the live Teams and device users and groups by address, for a template whose capture marked them so.
    .OUTPUTS
        PSCustomObject with Policy (hashtable of normalized policy params) and Rules (ordered map of
        rule name -> hashtable of normalized rule params).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($PolicySource, $RuleSource, $Reference, [switch]$KeepDefaults, [switch]$ByAddress)

    $Fields = Get-CIPPDlpComplianceFieldList
    $Policy = ConvertTo-CIPPDlpPolicyParams -Source $PolicySource -Reference $Reference -ByAddress:$ByAddress -ErrorAction Stop
    $Policy.Remove('Name') | Out-Null
    if ($Policy.ContainsKey('Locations')) { $Policy['Locations'] = @([CIPP.CippJson]::ConvertFromJson($Policy['Locations'])) }

    $Rules = [ordered]@{}
    $RuleList = @(foreach ($Rule in @($RuleSource)) { if ($Rule) { $Rule } })
    $RuleIndex = 0
    $Copilot = if ($Reference) { $Reference.ContainsKey('Locations') } else { $Policy.ContainsKey('Locations') }
    foreach ($Rule in $RuleList) {
        $RuleIndex++
        $RuleParams = ConvertTo-CIPPDlpRuleParams -Source $Rule -KeepDefaults:$KeepDefaults -Copilot:$Copilot
        $RuleName = [string]$RuleParams['Name']
        if ([string]::IsNullOrWhiteSpace($RuleName)) {
            $RuleName = if ($RuleList.Count -gt 1) { "$($PolicySource.Name) Rule $RuleIndex" } else { "$($PolicySource.Name) Rule" }
        }
        $RuleParams.Remove('Policy') | Out-Null
        $RuleParams.Remove('Name') | Out-Null
        # Expand the AdvancedRule JSON string into an object so the canonical comparison string is
        # independent of whitespace and key order (the service may reformat the blob it returns).
        # Unparseable JSON falls back to raw string comparison.
        if ($RuleParams.ContainsKey('AdvancedRule') -and $RuleParams['AdvancedRule'] -is [string]) {
            try { $RuleParams['AdvancedRule'] = $RuleParams['AdvancedRule'] | ConvertFrom-Json -ErrorAction Stop } catch {}
        }
        foreach ($Field in $Fields.HashtableRule) {
            if (-not $RuleParams.ContainsKey($Field)) { continue }
            $Flat = [ordered]@{}
            foreach ($Property in ([CIPP.CippJson]::ConvertFromJson($RuleParams[$Field])).PSObject.Properties) {
                $Items = @($Property.Value)
                $Flat[$Property.Name] = if ($Items.Count -eq 1) { $Items[0] } else { $Items }
            }
            $RuleParams[$Field] = $Flat
        }
        $Rules[$RuleName] = $RuleParams
    }

    return [pscustomobject]@{ Policy = $Policy; Rules = $Rules }
}

function Compare-CIPPDlpCompliancePolicy {
    <#
    .SYNOPSIS
        Compare a stored DLP template against the live policy + rules in a tenant and report drift.
    .DESCRIPTION
        Normalizes both sides through ConvertTo-CIPPDlpComparable and diffs them field by field
        (policy-level and per-rule, matched by rule name). Returns the overall state and the specific
        differing fields with their expected (template) and current (tenant) values, so callers can
        decide whether to remediate and can surface exactly what differs.
    .PARAMETER TenantFilter
        Target tenant.
    .PARAMETER Template
        The stored template object (already ConvertFrom-Json'd).
    .OUTPUTS
        PSCustomObject: Name, State ('Missing' | 'PendingDeletion' | 'InSync' | 'Drift'), Differences
        (array of { Scope, Field, Expected, Current }), Remediable (whether deploying the template changes any of
        them) and LocationRefusal (why the deploy cannot make the policy match: the template has no location, or the
        template's Copilot location or enforcement plane differs from the policy's, which CIPP does not change). A Teams or
        device list the template does not hold at all is reported, never removed, and does not stop the rest of the repair. A field outside ComparedWhenStated is compared from both sides, with Microsoft's defaults filling the
        gaps; a ComparedWhenStated field only when the template states it. A template marked CompleteSnapshot owns the
        whole policy: every field is compared from both sides, the deploy clears and removes what the template lacks,
        and a rule under the policy that the template lacks is reported as '(entire rule)' and never remediable. A
        setting CIPP knows it cannot copy (CaptureUncopied) that is set on the live policy or one of the template's rules
        is reported and never remediable. A setting whose parent (RuleClearing) is off or cleared is not compared. A
        live rule Microsoft is still deleting is ignored, and a template rule in that state is reported as pending
        deletion, never remediable.
    .PARAMETER LivePolicy
        The live policy, when the caller has already read it.
    .PARAMETER LiveRules
        The live policy's rules, when the caller has already read them.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $TenantFilter,
        [Parameter(Mandatory)] $Template,
        $LivePolicy,
        $LiveRules,
        [switch] $TemplateResolved
    )

    if (-not $TemplateResolved) { $Template = Resolve-CIPPDlpTemplate -Template $Template -TenantFilter $TenantFilter }
    $PolicyName = $Template.Name ?? $Template.name

    if (-not $PSBoundParameters.ContainsKey('LivePolicy')) {
        foreach ($Candidate in New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpCompliancePolicy' -cmdParams @{ IncludeExtendedProperties = $true } -Compliance -ErrorAction Stop) {
            if ($Candidate.Name -eq $PolicyName) { $LivePolicy = $Candidate; break }
        }
    }

    $Fields = Get-CIPPDlpComplianceFieldList
    if (-not $LivePolicy -or $LivePolicy.Mode -eq 'PendingDeletion') {
        foreach ($Rule in $Template.RuleParams) {
            if ($null -eq $Rule) { continue }
            foreach ($Field in $Fields.StatedOnly) {
                if ($null -eq $Rule.$Field) { continue }
                $null = ConvertTo-CIPPDlpRuleParams -Source $Rule -KeepDefaults
                break
            }
        }
        if ($LivePolicy) {
            return [pscustomobject]@{ Name = $PolicyName; State = 'PendingDeletion'; Differences = @(); Remediable = $false }
        }
        return [pscustomobject]@{ Name = $PolicyName; State = 'Missing'; Differences = @(); Remediable = $true }
    }

    if (-not $PSBoundParameters.ContainsKey('LiveRules')) {
        $LiveRules = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpComplianceRule' -cmdParams @{ Policy = $PolicyName } -Compliance -SkipTextReplacement -ErrorAction Stop)
    }
    $PendingDeletionRules = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $LiveRules = @(foreach ($Rule in @($LiveRules)) {
            if (-not $Rule) { continue }
            if ($Rule.Mode -eq 'PendingDeletion') { $null = $PendingDeletionRules.Add([string]$Rule.Name); continue }
            $Rule
        })

    $Complete = $Template.CompleteSnapshot -is [bool] -and $Template.CompleteSnapshot
    $Defaults = $Fields.RuleDefaults
    $Want = ConvertTo-CIPPDlpComparable -PolicySource $Template -RuleSource $Template.RuleParams -KeepDefaults
    $ByAddress = $Complete -or ($Template.ScopeByAddressHash -is [string] -and $Template.ScopeByAddressHash -eq (Get-CIPPDlpScopeStamp -Template $Template))
    $Have = ConvertTo-CIPPDlpComparable -PolicySource $LivePolicy -RuleSource $LiveRules -Reference $Want.Policy -ByAddress:$ByAddress
    $NotClearedKeys = @(if (-not $Complete -or -not $Want.Policy.ContainsKey('EndpointDlpLocation')) { $Fields.StatedOnly })

    $Differences = [System.Collections.Generic.List[object]]::new()
    $Remediable = $false
    $CaseSensitiveRuleFields = @('Comment', 'NotifyEmailCustomSenderDisplayName', 'NotifyEmailCustomSubject', 'NotifyEmailCustomText', 'NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations', 'NotifyPolicyTipUrl', 'PrependSubject', 'ModifySubject', 'ApplyHtmlDisclaimer', 'SetHeader')
    $LiveRulesByName = @{}
    if ($Complete) { foreach ($Rule in @($LiveRules)) { if ($Rule) { $LiveRulesByName[[string]$Rule.Name] = $Rule } } }

    # Policy-level diff
    $PolicyKeys = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Want.Policy.Keys), [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($Key in $Have.Policy.Keys) { if ($Complete -or -not $Fields.ComparedWhenStated.Contains($Key)) { $null = $PolicyKeys.Add($Key) } }
    foreach ($Key in $PolicyKeys) {
        if ($Key -in @('Locations', 'EnforcementPlanes') -or ($Complete -and $Fields.CaptureNotCarried.Contains($Key))) { continue }
        $Expected = $Want.Policy[$Key]
        $Current = $Have.Policy[$Key]
        $CaseSensitive = $Key -eq 'Comment'
        $ExpectedString = ConvertTo-CIPPComparableString -Value $Expected -CaseSensitive:$CaseSensitive
        $CurrentString = ConvertTo-CIPPComparableString -Value $Current -CaseSensitive:$CaseSensitive
        $Different = if ($CaseSensitive) { -not [StringComparer]::Ordinal.Equals($ExpectedString, $CurrentString) } else { $ExpectedString -ne $CurrentString }
        if ($Different) {
            $Differences.Add([pscustomobject]@{ Scope = 'Policy'; Field = $Key; Expected = $Expected; Current = $Current })
            if ($Key -notin $Fields.Location) {
                if ($Want.Policy.ContainsKey($Key) -or ($Complete -and $Key -ne 'Mode')) { $Remediable = $true }
            } else {
                foreach ($Location in @($Expected)) { if ($Location -and $Location -notin @($Current)) { $Remediable = $true } }
                if ($Complete -and -not ($Fields.BindingWorkloads.Contains($Key -replace 'Exception$') -and -not $Want.Policy.ContainsKey($Key))) { foreach ($Location in @($Current)) { if ($Location -and $Location -notin @($Expected)) { $Remediable = $true } } }
            }
        }
    }
    $LocationRefusal = $null
    $HaveLocations = @(if ($Have.Policy.ContainsKey('Locations')) { $Have.Policy['Locations'] })
    $TemplateLocations = @(foreach ($Key in $Want.Policy.Keys) { if ($Key -eq 'Locations' -or ($Key -in $Fields.Location -and $Key -notlike '*Exception')) { $Key } })
    if ($TemplateLocations.Count -eq 0 -and $HaveLocations.Count -gt 0) {
        $LocationRefusal = 'the template has no location; capture it again'
        $Differences.Add([pscustomobject]@{ Scope = 'Policy'; Field = "Locations ($LocationRefusal)"; Expected = $null; Current = $HaveLocations })
    } elseif ($Want.Policy.ContainsKey('Locations')) {
        $Scopes = foreach ($Side in @($Want.Policy, $Have.Policy)) {
            $Keys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($Entry in @($Side['Locations'])) {
                if ($null -eq $Entry) { continue }
                $null = $Keys.Add("location|$($Entry.Workload)|$($Entry.Location)")
                foreach ($List in @('Inclusions', 'Exclusions')) { foreach ($Member in @($Entry.$List)) { if ($Member) { $null = $Keys.Add("$($Entry.Location)|$List|$($Member.Type)|$($Member.Identity)") } } }
            }
            foreach ($Plane in @($Side['EnforcementPlanes'])) { if ($Plane) { $null = $Keys.Add("plane|$Plane") } }
            , $Keys
        }
        if (-not $Scopes[0].SetEquals($Scopes[1])) {
            $LocationRefusal = 'who or what the policy applies to in the tenant differs from the template, and CIPP does not change the location of an existing Copilot policy; remove the policy and deploy the template again'
            $Differences.Add([pscustomobject]@{ Scope = 'Policy'; Field = "Locations ($LocationRefusal)"; Expected = @($Want.Policy['Locations']); Current = $HaveLocations })
        }
    }
    foreach ($Location in $Fields.BindingWorkloads.Keys) {
        foreach ($Key in @($Location, "$($Location)Exception")) {
            if (-not $Complete) { continue }
            $Difference = $null
            foreach ($Candidate in $Differences) { if ($Candidate.Scope -eq 'Policy' -and $Candidate.Field -eq $Key) { $Difference = $Candidate; break } }
            if (-not $Difference) { continue }
            if (@(foreach ($Entry in @($Want.Policy[$Key])) { if ($Entry) { $Entry } }).Count -gt 0) { continue }
            $Difference.Field = "$Key (set on the policy but not in the template; CIPP does not remove it, so remove it in Purview or capture the template again)"
        }
    }
    if ($Complete) {
        foreach ($Name in Get-CIPPDlpUncopiedSetting -Item $LivePolicy -Carried $Fields.PolicyLookup -KnownOnly -Copilot:$Have.Policy.ContainsKey('Locations')) {
            if ($Name -eq 'PolicyCategory') { continue }
            $Differences.Add([pscustomobject]@{ Scope = 'Policy'; Field = $Name; Expected = $Fields.CaptureDefaults[$Name]; Current = $LivePolicy.$Name })
        }
    }

    # Rule-level diff (only rules the template defines; matched by name)
    foreach ($RuleName in @($Want.Rules.Keys)) {
        if (-not $Have.Rules.Contains($RuleName)) {
            if ($PendingDeletionRules.Contains($RuleName)) {
                $Differences.Add([pscustomobject]@{ Scope = "Rule '$RuleName'"; Field = '(entire rule)'; Expected = 'present'; Current = 'PendingDeletion' })
                continue
            }
            $Differences.Add([pscustomobject]@{ Scope = "Rule '$RuleName'"; Field = '(entire rule)'; Expected = 'present'; Current = 'missing' })
            $Remediable = $true
            continue
        }
        $WantRule = $Want.Rules[$RuleName]
        $HaveRule = $Have.Rules[$RuleName]
        $LiveRule = $LiveRulesByName[$RuleName]
        $UncopiedRuleFields = @(if ($LiveRule) { Get-CIPPDlpUncopiedSetting -Item $LiveRule -Carried $Fields.RuleLookup -KnownOnly -Copilot:$Want.Policy.ContainsKey('Locations') })
        $KeepAlert = $HaveRule['GenerateAlert'] -and -not $WantRule['GenerateAlert'] -and 'AlertProperties' -in $UncopiedRuleFields
        $Dependents = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Parent in $Fields.RuleClearing.Keys) {
            if ((-not $Complete -and $Parent -ne 'BlockAccess') -or -not $Fields.RuleClearing[$Parent].Dependents) { continue }
            $ParentValue = "$($WantRule[$Parent])"
            $ParentEnabled = if ($Parent -eq 'BlockAccess') { $ParentValue -eq 'True' } else { $ParentValue -notin @('', 'False') }
            if ($ParentEnabled) { continue }
            foreach ($Dependent in $Fields.RuleClearing[$Parent].Dependents) { $null = $Dependents.Add($Dependent) }
        }
        foreach ($SitField in @('ContentContainsSensitiveInformation', 'ExceptIfContentContainsSensitiveInformation')) {
            if (-not ($WantRule.ContainsKey($SitField) -and $HaveRule.ContainsKey($SitField))) { continue }
            $Sit = ConvertTo-CIPPDlpComparableSit -Want $WantRule[$SitField] -Have $HaveRule[$SitField]
            $WantRule[$SitField] = $Sit.Want
            $HaveRule[$SitField] = $Sit.Have
        }
        $RuleKeys = [System.Collections.Generic.HashSet[string]]::new([string[]]@($WantRule.Keys), [System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Key in $HaveRule.Keys) { if ($Complete -or -not $Fields.ComparedWhenStated.Contains($Key)) { $null = $RuleKeys.Add($Key) } }
        foreach ($Key in $RuleKeys) {
            if ($Dependents.Contains($Key) -or ($Complete -and $Fields.CaptureNotCarried.Contains($Key))) { continue }
            $Expected = if ($WantRule.ContainsKey($Key)) { $WantRule[$Key] } else { $Defaults[$Key] }
            $Current = if ($HaveRule.ContainsKey($Key)) { $HaveRule[$Key] } else { $Defaults[$Key] }
            $CaseSensitive = $Key -like '*Patterns' -or $Key -in $CaseSensitiveRuleFields
            $ExpectedString = ConvertTo-CIPPComparableString -Value $Expected -CaseSensitive:$CaseSensitive
            $CurrentString = ConvertTo-CIPPComparableString -Value $Current -CaseSensitive:$CaseSensitive
            $Different = if ($CaseSensitive) { -not [StringComparer]::Ordinal.Equals($ExpectedString, $CurrentString) } else { $ExpectedString -ne $CurrentString }
            if ($Different) {
                $Differences.Add([pscustomobject]@{ Scope = "Rule '$RuleName'"; Field = $Key; Expected = $WantRule[$Key] ?? $Defaults[$Key]; Current = $HaveRule[$Key] ?? $Defaults[$Key] })
                if ($KeepAlert -and $Key -eq 'GenerateAlert') { continue }
                if ($WantRule.ContainsKey($Key) -or $Key -in $Fields.ResetWhenUnstated -or ($Complete -and $Key -notin $NotClearedKeys)) { $Remediable = $true }
            }
        }
        foreach ($Name in $UncopiedRuleFields) {
            if ($Dependents.Contains($Name) -and -not ($KeepAlert -and $Name -eq 'AlertProperties')) { continue }
            $Differences.Add([pscustomobject]@{ Scope = "Rule '$RuleName'"; Field = $Name; Expected = $Fields.CaptureDefaults[$Name]; Current = $LiveRule.$Name })
        }
    }

    if ($Complete) {
        foreach ($RuleName in @($Have.Rules.Keys)) {
            if (-not $Want.Rules.Contains($RuleName)) {
                $Differences.Add([pscustomobject]@{ Scope = "Rule '$RuleName'"; Field = '(entire rule)'; Expected = 'absent'; Current = 'present' })
            }
        }
    }

    $State = if ($Differences.Count -eq 0) { 'InSync' } else { 'Drift' }
    if ($LocationRefusal) { $Remediable = $false }
    return [pscustomobject]@{ Name = $PolicyName; State = $State; Differences = @($Differences); Remediable = $Remediable; LocationRefusal = $LocationRefusal }
}
