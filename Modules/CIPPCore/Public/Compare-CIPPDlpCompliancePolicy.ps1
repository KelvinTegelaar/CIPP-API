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
        The template's normalized policy parameters, when normalizing the live side.
    .OUTPUTS
        PSCustomObject with Policy (hashtable of normalized policy params) and Rules (ordered map of
        rule name -> hashtable of normalized rule params).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($PolicySource, $RuleSource, $Reference, [switch]$KeepDefaults)

    $Fields = Get-CIPPDlpComplianceFieldList
    $Policy = ConvertTo-CIPPDlpPolicyParams -Source $PolicySource -Reference $Reference -ErrorAction Stop
    $Policy.Remove('Name') | Out-Null

    $Rules = [ordered]@{}
    $RuleList = @(foreach ($Rule in @($RuleSource)) { if ($Rule) { $Rule } })
    $RuleIndex = 0
    foreach ($Rule in $RuleList) {
        $RuleIndex++
        $RuleParams = ConvertTo-CIPPDlpRuleParams -Source $Rule -KeepDefaults:$KeepDefaults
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
        (array of { Scope, Field, Expected, Current }) and Remediable (whether deploying the template changes any of
        them: the deploy never clears a setting or removes a location the template does not state). A field outside
        ComparedWhenStated is compared from both sides, with Microsoft's defaults filling the gaps; a
        ComparedWhenStated field only when the template states it.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $TenantFilter,
        [Parameter(Mandatory)] $Template
    )

    $PolicyName = $Template.Name ?? $Template.name

    $LivePolicy = $null
    foreach ($Candidate in New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpCompliancePolicy' -cmdParams @{ IncludeExtendedProperties = $true } -Compliance -ErrorAction Stop) {
        if ($Candidate.Name -eq $PolicyName) { $LivePolicy = $Candidate; break }
    }

    if (-not $LivePolicy) {
        return [pscustomobject]@{ Name = $PolicyName; State = 'Missing'; Differences = @(); Remediable = $true }
    }
    if ($LivePolicy.Mode -eq 'PendingDeletion') {
        return [pscustomobject]@{ Name = $PolicyName; State = 'PendingDeletion'; Differences = @(); Remediable = $false }
    }

    $LiveRules = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpComplianceRule' -cmdParams @{ Policy = $PolicyName } -Compliance -ErrorAction Stop)

    $Fields = Get-CIPPDlpComplianceFieldList
    $Defaults = $Fields.RuleDefaults
    $Want = ConvertTo-CIPPDlpComparable -PolicySource $Template -RuleSource $Template.RuleParams -KeepDefaults
    $Have = ConvertTo-CIPPDlpComparable -PolicySource $LivePolicy -RuleSource $LiveRules -Reference $Want.Policy

    $Differences = [System.Collections.Generic.List[object]]::new()
    $Remediable = $false
    $CaseSensitiveRuleFields = @('NotifyEmailCustomSenderDisplayName', 'NotifyEmailCustomSubject', 'NotifyEmailCustomText', 'NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations', 'PrependSubject', 'ModifySubject', 'ApplyHtmlDisclaimer', 'SetHeader')

    # Policy-level diff
    $PolicyKeys = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Want.Policy.Keys), [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($Key in $Have.Policy.Keys) { if (-not $Fields.ComparedWhenStated.Contains($Key)) { $null = $PolicyKeys.Add($Key) } }
    foreach ($Key in $PolicyKeys) {
        $Expected = $Want.Policy[$Key]
        $Current = $Have.Policy[$Key]
        if ((ConvertTo-CIPPComparableString -Value $Expected) -ne (ConvertTo-CIPPComparableString -Value $Current)) {
            $Differences.Add([pscustomobject]@{ Scope = 'Policy'; Field = $Key; Expected = $Expected; Current = $Current })
            if ($Key -notin $Fields.Location) {
                if ($Want.Policy.ContainsKey($Key)) { $Remediable = $true }
            } else {
                foreach ($Location in @($Expected)) { if ($Location -and $Location -notin @($Current)) { $Remediable = $true } }
            }
        }
    }

    # Rule-level diff (only rules the template defines; matched by name)
    foreach ($RuleName in @($Want.Rules.Keys)) {
        if (-not $Have.Rules.Contains($RuleName)) {
            $Differences.Add([pscustomobject]@{ Scope = "Rule '$RuleName'"; Field = '(entire rule)'; Expected = 'present'; Current = 'missing' })
            $Remediable = $true
            continue
        }
        $WantRule = $Want.Rules[$RuleName]
        $HaveRule = $Have.Rules[$RuleName]
        $BlockEnabled = [string]$WantRule['BlockAccess'] -eq 'True'
        foreach ($SitField in @('ContentContainsSensitiveInformation', 'ExceptIfContentContainsSensitiveInformation')) {
            if (-not ($WantRule.ContainsKey($SitField) -and $HaveRule.ContainsKey($SitField))) { continue }
            $Sit = ConvertTo-CIPPDlpComparableSit -Want $WantRule[$SitField] -Have $HaveRule[$SitField]
            $WantRule[$SitField] = $Sit.Want
            $HaveRule[$SitField] = $Sit.Have
        }
        $RuleKeys = [System.Collections.Generic.HashSet[string]]::new([string[]]@($WantRule.Keys), [System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Key in $HaveRule.Keys) { if (-not $Fields.ComparedWhenStated.Contains($Key)) { $null = $RuleKeys.Add($Key) } }
        foreach ($Key in $RuleKeys) {
            if ($Key -eq 'BlockAccessScope' -and -not $BlockEnabled) { continue }
            $Expected = if ($WantRule.ContainsKey($Key)) { $WantRule[$Key] } else { $Defaults[$Key] }
            $Current = if ($HaveRule.ContainsKey($Key)) { $HaveRule[$Key] } else { $Defaults[$Key] }
            $CaseSensitive = $Key -like '*Patterns' -or $Key -in $CaseSensitiveRuleFields
            $ExpectedString = ConvertTo-CIPPComparableString -Value $Expected -CaseSensitive:$CaseSensitive
            $CurrentString = ConvertTo-CIPPComparableString -Value $Current -CaseSensitive:$CaseSensitive
            $Different = if ($CaseSensitive) { -not [StringComparer]::Ordinal.Equals($ExpectedString, $CurrentString) } else { $ExpectedString -ne $CurrentString }
            if ($Different) {
                $Differences.Add([pscustomobject]@{ Scope = "Rule '$RuleName'"; Field = $Key; Expected = $WantRule[$Key] ?? $Defaults[$Key]; Current = $HaveRule[$Key] ?? $Defaults[$Key] })
                if ($WantRule.ContainsKey($Key) -or $Key -in $Fields.ResetWhenUnstated) { $Remediable = $true }
            }
        }
    }

    $State = if ($Differences.Count -eq 0) { 'InSync' } else { 'Drift' }
    return [pscustomobject]@{ Name = $PolicyName; State = $State; Differences = @($Differences); Remediable = $Remediable }
}
