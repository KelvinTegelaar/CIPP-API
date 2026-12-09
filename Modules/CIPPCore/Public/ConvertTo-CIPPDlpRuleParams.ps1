function ConvertTo-CIPPDlpRuleParams {
    <#
    .SYNOPSIS
        Build the DLP rule parameters from a template rule or a Get-DlpComplianceRule result.
    .DESCRIPTION
        Shared by template capture, deploy and drift comparison. Filters through the allowlist, keeps AdvancedRule or
        the flat conditions (never both), converts sensitive information types to input form, splits the settings
        Microsoft reads back comma-joined, and writes each single-hashtable setting as JSON text. The device
        notification link is sent as text. RestrictAccess and EndpointDlpRestrictions use one object per restriction.
        Device restrictions use the text values Microsoft reads back, with appgroup and defaultmessage defaulting to
        none. Empty device settings are dropped on live reads and refused in templates. Other settings that hold
        Microsoft's default are dropped unless earlier versions stored them (Disabled, BlockAccess, BlockAccessScope,
        ReportSeverityLevel).
    .PARAMETER Source
        The rule object.
    .PARAMETER KeepDefaults
        Normalize a template rule. Keep stated defaults and reject explicitly empty device settings.
    .PARAMETER Copilot
        The rule belongs to a Copilot policy whose Locations a template carries: RestrictAccess and RestrictWebGrounding
        are kept too, a false RestrictWebGrounding left out, so a template states the web search block only when it sets
        it.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Source,
        [switch]$KeepDefaults,
        [switch]$Copilot
    )

    $Fields = Get-CIPPDlpComplianceFieldList
    $Present = @(foreach ($Property in $Source.PSObject.Properties) {
            if ($null -eq $Property.Value -or ($Property.Value -is [string] -and $Property.Value -eq '')) { continue }
            if ($Property.Value -is [array]) { if ($Property.Value.Length -eq 0) { continue } } elseif ($Property.Value -is [System.Collections.ICollection] -and $Property.Value.PSBase.Count -eq 0) { continue }
            if ($Fields.RuleLookup.Contains($Property.Name) -or ($Copilot -and $Property.Name -in $Fields.CopilotSettings)) { $Property.Name }
        })
    $Params = @{}
    if ($Present.Count -gt 0) {
        $Params = Format-CIPPCompliancePolicyParams -Source $Source -AllowedFields $Present
        $Params = Resolve-CIPPDlpAdvancedRule -Source $Source -RuleParams $Params
    }
    foreach ($SitField in @('ContentContainsSensitiveInformation', 'ExceptIfContentContainsSensitiveInformation')) {
        if ($Params.ContainsKey($SitField)) {
            $Params[$SitField] = @(ConvertTo-CIPPSensitiveInformationType -SensitiveInformation $Params[$SitField])
        }
    }
    foreach ($Field in $Fields.JoinedRule) {
        if ($Params.ContainsKey($Field) -and $Params[$Field] -is [string]) {
            $Parts = @(foreach ($Part in $Params[$Field].Split(',')) { if ($Part.Trim()) { $Part.Trim() } })
            if ($Parts.Count -gt 0) { $Params[$Field] = $Parts } else { $Params.Remove($Field) }
        }
    }
    foreach ($Field in $Fields.HashtableRule) {
        if (-not $Params.ContainsKey($Field)) { continue }
        $Value = $Params[$Field]
        if ($Value -is [string] -and $Value -match '^%[^%\s"]+%$') { continue }
        if ($Value -is [string]) {
            $Value = try { [CIPP.CippJson]::ConvertFromJson($Value) } catch { throw [System.ArgumentException]::new("DLP rule setting '$Field' must be a JSON object of names and values.") }
        }
        $Entries = [System.Collections.Generic.SortedDictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
        if ($Value -is [System.Collections.IDictionary]) {
            foreach ($Key in $Value.PSBase.Keys) { $Entries[[string]$Key] = $Value[$Key] }
        } elseif ($Value -is [System.Management.Automation.PSCustomObject]) {
            foreach ($Property in $Value.PSObject.Properties) { $Entries[$Property.Name] = $Property.Value }
        } else {
            foreach ($Pair in @($Value)) {
                if ($null -eq $Pair) { continue }
                if ($Pair -is [string] -or $Pair -is [ValueType] -or $null -eq $Pair._key) { throw [System.ArgumentException]::new("DLP rule setting '$Field' must be a JSON object of names and values.") }
                $Entries[[string]$Pair._key] = $Pair._value
            }
        }
        $Clean = [ordered]@{}
        foreach ($Key in $Entries.PSBase.Keys) {
            $Item = @($Entries[$Key])
            if ($Item.Count -eq 0 -or ($Item.Count -eq 1 -and ($null -eq $Item[0] -or ($Item[0] -is [bool] -and -not $Item[0])))) { continue }
            if ($Field -eq 'NotifyEndpointUser' -and $Item.Count -eq 1) {
                if ($Item[0] -is [string] -and [string]::IsNullOrWhiteSpace($Item[0])) { continue }
                if ($Key -eq 'NotificationHyperLink') { $Clean[$Key] = $Item[0]; continue }
            }
            $Clean[$Key] = $Entries[$Key]
        }
        if ($Clean.PSBase.Count -gt 0) { $Params[$Field] = [CIPP.CippJson]::ToJson($Clean, 5) ?? (ConvertTo-Json -InputObject $Clean -Depth 5 -Compress) } else { $Params.Remove($Field) }
    }
    if ($Params.ContainsKey('RestrictWebGrounding') -and "$($Params['RestrictWebGrounding'])" -eq 'False') { $Params.Remove('RestrictWebGrounding') }
    foreach ($Field in @('RestrictAccess', 'EndpointDlpRestrictions')) {
        if (-not $Params.ContainsKey($Field)) { continue }
        $Restrictions = @(foreach ($Item in @($Params[$Field])) {
                $Entry = [ordered]@{}
                if ($Field -eq 'EndpointDlpRestrictions') {
                    if ($Item -is [System.Management.Automation.PSCustomObject]) {
                        foreach ($Property in $Item.PSObject.Properties) {
                            $Value = $Property.Value
                            if ($Value -is [ValueType]) {
                                $Value = [string]$Value
                            } elseif ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
                                $Value = @(foreach ($Group in $Value) {
                                        if ($Group -isnot [System.Management.Automation.PSCustomObject]) { $Group; continue }
                                        $Member = [ordered]@{}
                                        foreach ($Part in $Group.PSObject.Properties) { $Member[$Part.Name] = if ($Part.Value -is [ValueType]) { [string]$Part.Value } else { $Part.Value } }
                                        [pscustomobject]$Member
                                    })
                            }
                            $Entry[$Property.Name] = $Value
                        }
                    } else {
                        foreach ($Pair in @($Item)) {
                            if ($null -eq $Pair._key) { continue }
                            $Value = $Pair._value
                            if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
                                $Value = @(foreach ($Group in $Value) {
                                        $Parts = @($Group)
                                        if ($Parts.Count -eq 0 -or $null -eq $Parts[0]._key) { $Group; continue }
                                        $Member = [ordered]@{}
                                        foreach ($Part in $Parts) { $Member[[string]$Part._key] = $Part._value }
                                        [pscustomobject]$Member
                                    })
                            }
                            $Entry[[string]$Pair._key] = $Value
                        }
                    }
                    if (-not "$($Entry['setting'])" -or -not "$($Entry['value'])") { throw [System.ArgumentException]::new("DLP rule setting 'EndpointDlpRestrictions' must be a list of objects with a setting and a value.") }
                    foreach ($Key in @('appgroup', 'defaultmessage')) { if (-not $Entry.Contains($Key)) { $Entry[$Key] = 'none' } }
                    if ($Entry.Contains('cloudEgressGroup')) {
                        $Groups = $Entry['cloudEgressGroup']
                        if ($null -eq $Groups -or @($Groups).Count -eq 0 -or ($Groups -is [string] -and [string]::IsNullOrWhiteSpace($Groups))) {
                            if ($KeepDefaults) {
                                throw [System.ArgumentException]::new("DLP rule setting 'EndpointDlpRestrictions' has an empty sensitive service domain group list. Name at least one group for this tenant, or leave the group list out.")
                            }
                            $Entry.Remove('cloudEgressGroup')
                        } elseif ($KeepDefaults) {
                            foreach ($Group in $Groups) {
                                if ($Group -is [pscustomobject] -and [string]::IsNullOrWhiteSpace($Group.id)) {
                                    throw [System.ArgumentException]::new("DLP rule setting 'EndpointDlpRestrictions' lists a sensitive service domain group without an ID. Give the group an ID for this tenant.")
                                }
                            }
                        }
                    }
                } elseif ($Item -is [System.Management.Automation.PSCustomObject]) {
                    foreach ($Key in @('setting', 'value')) { if ("$($Item.$Key)") { $Entry[$Key] = [string]$Item.$Key } }
                } else {
                    foreach ($Pair in @($Item)) { if ($Pair._key -in @('setting', 'value') -and "$($Pair._value)") { $Entry[([string]$Pair._key).ToLowerInvariant()] = [string]$Pair._value } }
                }
                if ([string]::IsNullOrWhiteSpace($Entry['value'])) { throw [System.ArgumentException]::new("DLP rule setting 'RestrictAccess' must be a list of objects with a setting and a value.") }
                [pscustomobject]$Entry
            })
        if ($Restrictions.Count -gt 0) { $Params[$Field] = $Restrictions } else { $Params.Remove($Field) }
    }
    if ($KeepDefaults) {
        foreach ($Field in $Fields.StatedOnly) {
            if ($null -ne $Source.$Field -and -not $Params.ContainsKey($Field)) {
                throw [System.ArgumentException]::new("DLP rule setting '$Field' is empty. State at least one value, or leave the setting out.")
            }
        }
    }
    $Defaults = $Fields.RuleDefaults
    foreach ($Field in @($Params.Keys)) {
        if ($Defaults.ContainsKey($Field) -and [string]$Params[$Field] -eq [string]$Defaults[$Field]) {
            if ($KeepDefaults -or $Field -in $Fields.ResetWhenUnstated) { $Params[$Field] = $Defaults[$Field] } else { $Params.Remove($Field) }
        }
    }
    return $Params
}
