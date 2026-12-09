function Resolve-CIPPDlpTemplate {
    <#
    .SYNOPSIS
        Returns a copy of a DLP template with %variables% resolved for a tenant.
    .DESCRIPTION
        Shared by the deploy and the drift compare, so both see the same values. The template is resolved as JSON, so a
        list variable that is an entry of a list becomes its entries. The advanced conditions and the other rule settings
        stored as JSON text are resolved as JSON of their own first and are kept out of the template pass. Microsoft's
        documented %%Name%% notification placeholders are left out of the resolution. A template with no text shaped like
        a %token% is returned as it is.

        Throws an ArgumentException, before anything is written or graded, when a setting the template states through a
        variable says nothing once the variables are filled in, judged by the deploy's own conversion; when the mode is
        not one of the four modes, a policy or rule name is not one text value, two given rule names are the same, or a
        variable changes the rules; when an advanced rule is not valid JSON or loses a value list or a condition; or when
        a setting stored as JSON text is a variable with no value.
    .PARAMETER Template
        The DLP template object.
    .PARAMETER TenantFilter
        The tenant whose values are used.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Template,
        [Parameter(Mandatory)] [string] $TenantFilter
    )

    $Json = [CIPP.CippJson]::ToJson($Template, 100) ?? (ConvertTo-Json -InputObject $Template -Depth 100 -Compress)
    $TokenShape = '%[^%\s"]+%'
    if ($Json -notmatch $TokenShape) { return $Template }

    $Placeholder = '%%(AppliedActions|BlockedMessageInfo|ContentId|ContentURL|EmailRecipients|EmailSubject|FileName|FileOwner|MatchedConditions|MatchedConditionsAndValues|MatchedSITAndSurroundingcontext|PolicyName|PolicyRule|ProcessName|SiteAdmin|TimestampForIncidentOccurrence|UserEmail|Workload)%%'
    $EscapedPlaceholder = '\u0025\u0025$1\u0025\u0025'
    $Fields = Get-CIPPDlpComplianceFieldList
    $JsonFields = @('AdvancedRule'; $Fields.HashtableRule)
    $TemplateRules = @($Template.RuleParams)

    $InnerJson = $false
    foreach ($Rule in $TemplateRules) {
        foreach ($Field in $JsonFields) {
            $Value = $Rule.$Field
            if ($Value -is [string] -and $Value -match '^\s*[[{]' -and $Value -match $TokenShape) { $InnerJson = $true; break }
        }
        if ($InnerJson) { break }
    }
    $InnerValues = [System.Collections.Generic.List[object]]::new()
    if ($InnerJson) {
        $Copy = [CIPP.CippJson]::ConvertFromJson($Json)
        $CopyRules = @($Copy.RuleParams)
        for ($Index = 0; $Index -lt $CopyRules.Count; $Index++) {
            $Rule = $CopyRules[$Index]
            if ($null -eq $Rule) { continue }
            foreach ($Field in $JsonFields) {
                $Value = $Rule.$Field
                if ($Value -isnot [string] -or $Value -notmatch '^\s*[[{]' -or $Value -notmatch $TokenShape) { continue }
                if ($Value.Contains('%%')) { $Value = $Value -replace $Placeholder, $EscapedPlaceholder }
                $Value = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $Value -EscapeForJson
                $Marker = "{cipp-inner-$($InnerValues.Count)}"
                $InnerValues.Add(@($Index, $Field, ($Value -replace $Placeholder.Replace('%', '\\u0025'), '%%$1%%'), $Marker))
                $Rule.$Field = $Marker
            }
        }
        $Json = [CIPP.CippJson]::ToJson($Copy, 100) ?? (ConvertTo-Json -InputObject $Copy -Depth 100 -Compress)
    }
    if ($Json.Contains('%%')) { $Json = $Json -replace $Placeholder, $EscapedPlaceholder }
    $Resolved = [CIPP.CippJson]::ConvertFromJson((Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $Json -EscapeForJson))

    $ResolvedRules = @($Resolved.RuleParams)
    if ($ResolvedRules.Count -ne $TemplateRules.Count) {
        throw [System.ArgumentException]::new("A variable changes the number of rules in the template from $($TemplateRules.Count) to $($ResolvedRules.Count) for this tenant. Use a List variable for several values, not a Collection or JSON variable.")
    }
    foreach ($Inner in $InnerValues) {
        if ($ResolvedRules[$Inner[0]].($Inner[1]) -cne $Inner[3]) {
            throw [System.ArgumentException]::new('A variable changes the rules in the template for this tenant. Use a List variable for several values, not a Collection or JSON variable.')
        }
        $ResolvedRules[$Inner[0]].($Inner[1]) = $Inner[2]
    }

    $EmptyList = '\[\s*\]'
    $JsonString = '"(?:[^"\\]|\\.)*"'
    $Condition = '(?<!\\)"ConditionName"\s*:\s*"([^"]*)"'
    $RuleNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    for ($Index = -1; $Index -lt $ResolvedRules.Count; $Index++) {
        $Before = if ($Index -lt 0) { $Template } else { $TemplateRules[$Index] }
        $After = if ($Index -lt 0) { $Resolved } else { $ResolvedRules[$Index] }
        if ($null -eq $After -and $null -eq $Before) { continue }
        if ($null -eq $After) {
            throw [System.ArgumentException]::new("Rule $($Index + 1) of the template is empty for this tenant once its variables are filled in. Give the variable a value.")
        }
        if ("$(@($Before.Name))".Contains('%') -and ($After.Name -isnot [string] -or [string]::IsNullOrWhiteSpace($After.Name))) {
            throw [System.ArgumentException]::new("The $(if ($Index -lt 0) { 'policy' } else { 'rule' }) name '$($Before.Name)' does not resolve to one name for this tenant. Give the variable a single text value.")
        }
        $RuleName = [string]$After.Name
        $Where = if ($Index -lt 0) { '' } else { " of rule '$(if ($RuleName) { $RuleName } else { $Index + 1 })'" }
        if ($Index -ge 0 -and $RuleName -and -not $RuleNames.Add($RuleName)) {
            throw [System.ArgumentException]::new("Multiple DLP rules resolve to the same name '$RuleName' for this tenant. Give each rule a distinct name.")
        }
        if ($Index -ge 0 -and ([CIPP.CippJson]::ToJson($Before, 100) ?? (ConvertTo-Json -InputObject $Before -Depth 100 -Compress)) -notmatch $TokenShape) { continue }
        $Params = if ($Index -lt 0) { ConvertTo-CIPPDlpPolicyParams -Source $After } else { ConvertTo-CIPPDlpRuleParams -Source $After -KeepDefaults }
        foreach ($Property in $Before.PSObject.Properties) {
            $Name = $Property.Name
            if (-not [string]::IsNullOrWhiteSpace("$(@($Params[$Name]))") -and ($Name -ne 'Mode' -or $Params[$Name] -is [string])) { continue }
            if ($Index -lt 0 -and $Name -notin $Fields.Policy) { continue }
            if ($Index -ge 0 -and (-not $Fields.RuleLookup.Contains($Name) -or ($Params.ContainsKey('AdvancedRule') -and $Name -in $Fields.RuleConditions))) { continue }
            $Original = $Property.Value
            if (($Original -is [string] ? $Original : ([CIPP.CippJson]::ToJson($Original, 100) ?? (ConvertTo-Json -InputObject $Original -Depth 100 -Compress))) -notmatch $TokenShape) { continue }
            if ($Name -eq 'Mode') {
                throw [System.ArgumentException]::new("The policy mode '$Original' has no valid value for this tenant. Set the variable to one of: $($Fields.ValidPolicyModes -join ', ').")
            }
            throw [System.ArgumentException]::new("The DLP setting '$Name'$Where says nothing for this tenant once its variables are filled in. Give the variable a value, and a List variable at least one entry.")
        }
        if ($Index -lt 0) { continue }
        foreach ($Field in $JsonFields) {
            if ($Params[$Field] -is [string] -and $Params[$Field] -match "^$TokenShape$") {
                throw [System.ArgumentException]::new("The DLP setting '$Field'$Where is the variable $($Params[$Field]), which has no value for this tenant. Give the variable a value.")
            }
        }
        $Original = $Before.AdvancedRule
        $OriginalText = $Original -is [string] ? $Original : ([CIPP.CippJson]::ToJson($Original, 100) ?? (ConvertTo-Json -InputObject $Original -Depth 100 -Compress))
        if ($OriginalText -notmatch $TokenShape) { continue }
        $Value = $After.AdvancedRule
        $Parsed = if ($Value -is [string]) { try { [CIPP.CippJson]::ConvertFromJson($Value) } catch { $null } } else { $Value }
        if ($Parsed -isnot [System.Management.Automation.PSCustomObject] -and $Parsed -isnot [System.Collections.IDictionary]) {
            throw [System.ArgumentException]::new("The DLP setting 'AdvancedRule'$Where is not valid JSON for this tenant once its variables are filled in. Check the variable's value; use a List variable for several values.")
        }
        if ($OriginalText -notmatch '^\s*[[{]') { continue }
        $Text = $Value -is [string] ? $Value : ([CIPP.CippJson]::ToJson($Value, 100) ?? (ConvertTo-Json -InputObject $Value -Depth 100 -Compress))
        if ([regex]::Matches(($Text -replace $JsonString, '""'), $EmptyList).Count -gt [regex]::Matches(($OriginalText -replace $JsonString, '""'), $EmptyList).Count) {
            throw [System.ArgumentException]::new("The DLP setting 'AdvancedRule'$Where resolved to an empty list for this tenant. Give the list variable at least one entry.")
        }
        $Conditions = @(foreach ($Match in [regex]::Matches($Text, $Condition)) { $Match.Groups[1].Value }) -join ', '
        $OriginalConditions = @(foreach ($Match in [regex]::Matches($OriginalText, $Condition)) { $Match.Groups[1].Value }) -join ', '
        if ($Conditions -cne $OriginalConditions) {
            throw [System.ArgumentException]::new("A variable changes the conditions in the advanced rule$Where from '$OriginalConditions' to '$Conditions' for this tenant. Use a List variable for several values, not a Collection or JSON variable.")
        }
    }
    return $Resolved
}
