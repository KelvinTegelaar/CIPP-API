function Invoke-ExecIntuneConflictCheck {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Endpoint.MEM.Read
    .SYNOPSIS
        Check Intune templates for setting conflicts before deploying them
    .DESCRIPTION
        Compares settings catalog templates with every settings catalog and endpoint security policy in a tenant, and with each other, before they are deployed. Changes nothing in the tenant. Returns one row per setting that a template and another policy both configure: Conflict when a single value differs, Review when a list, a repeatable group item or a secret differs or cannot be compared, Duplicate when both set the same value. Assignments are not evaluated. Metadata.OverwriteTargets lists the tenant policies that deploying the templates would replace. Works for one tenant at a time.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Body.tenantFilter
    # GUIDs of the settings catalog templates to check
    $TemplateIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($Item in @($Request.Body.templates)) {
        $TemplateId = [string]($Item.value ?? $Item)
        if (-not [string]::IsNullOrWhiteSpace($TemplateId)) { $null = $TemplateIds.Add($TemplateId) }
    }

    if (-not $TenantFilter -or $TenantFilter -eq 'AllTenants') {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'The conflict check works on one tenant at a time. Select a single tenant.' }
            })
    }
    if ($TemplateIds.Count -eq 0) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'Select at least one template to check.' }
            })
    }

    $StatusOrder = @{ Conflict = 0; Review = 1; Duplicate = 2 }

    try {
        $DefinitionIndex = Get-CIPPIntuneDefinitionIndex
        # Templates first, then tenant policies: a template is compared with every source after it
        $Sources = [System.Collections.Generic.List[object]]::new()
        foreach ($TemplateId in $TemplateIds) {
            $Template = Get-CIPPIntuneTemplateForTenant -TemplateGuid $TemplateId -TenantFilter $TenantFilter -Label 'Conflict check'
            if (-not $Template) { throw [System.Management.Automation.ItemNotFoundException]::new("Template '$TemplateId' not found.") }
            if ($Template.TemplateType -ne 'Catalog') {
                throw [System.ArgumentException]::new("Template '$($Template.DisplayName)' is not a settings catalog template. Only settings catalog and endpoint security templates can be checked.")
            }
            if (@($Template.Object.settings).Where({ $_.settingInstance }).Count -eq 0) {
                throw [System.ArgumentException]::new("Template '$($Template.DisplayName)' holds no settings that can be deployed to this tenant, so there is nothing to check.")
            }
            $Sources.Add(@{
                    IsTemplate = $true
                    Id         = $TemplateId
                    Name       = [string]$Template.DisplayName
                    DeployName = [string]$Template.PolicyName
                    Policy     = $Template.Object
                })
        }

        $BulkResults = @(New-GraphBulkRequest -tenantid $TenantFilter -Requests @(
                @{ id = 'Groups'; method = 'GET'; url = '/groups?$top=999&$select=id,displayName' }
                @{ id = 'Policies'; method = 'GET'; url = '/deviceManagement/configurationPolicies?$expand=assignments,settings&$top=1000' }
            ))
        # A missing, failed or half-paged read would report a tenant as free of conflicts
        $Reads = @{}
        foreach ($ReadName in 'Policies', 'Groups') {
            $Read = $null
            foreach ($Result in $BulkResults) { if ($Result.id -eq $ReadName) { $Read = $Result; break } }
            if ($null -eq $Read -or $null -eq $Read.status -or $Read.status -lt 200 -or $Read.status -ge 300 -or $Read.PagingIncomplete) {
                $Reason = $Read.body.error.message ?? $Read.PagingError ?? 'no response from Microsoft Graph'
                throw "Could not read the tenant's Intune $($ReadName.ToLowerInvariant()): $Reason"
            }
            $Reads[$ReadName] = $Read
        }
        $GroupLookup = @{}
        foreach ($Group in @($Reads.Groups.body.value)) { if ($Group.id) { $GroupLookup[$Group.id] = $Group.displayName } }

        $TenantPolicies = @($Reads.Policies.body.value)
        $OverwriteTargets = [System.Collections.Generic.List[object]]::new()
        foreach ($Source in $Sources) {
            $Target = Find-CIPPFuzzyPolicyMatch -DisplayName $Source.DeployName -ExistingPolicies $TenantPolicies -NameProperty 'name'
            if (-not $Target) { continue }
            $Source.OverwritesId = [string]$Target.Policy.id
            $OverwriteTargets.Add([PSCustomObject]@{ Template = $Source.Name; Policy = $Target.OriginalName; PolicyId = $Target.Policy.id })
        }

        $PolicyCount = 0
        foreach ($Policy in $TenantPolicies) {
            if ($null -eq $Policy) { continue }
            $ListItem = ConvertTo-CIPPIntunePolicyListItem -Policy $Policy -URLName 'ConfigurationPolicies' -DefaultPolicyTypeName 'Device Configuration' -GroupLookup $GroupLookup
            if ($null -eq $ListItem) { continue }
            $PolicyCount++
            $Sources.Add(@{
                    IsTemplate = $false
                    Id         = [string]$ListItem.id
                    Name       = [string]$ListItem.displayName
                    Policy     = $ListItem
                    Assignment = [string]$ListItem.PolicyAssignment
                    Exclude    = [string]$ListItem.PolicyExclude
                })
        }

        foreach ($Source in $Sources) {
            $Settings = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($Setting in @(ConvertTo-CIPPIntunePolicySetting -Policy $Source.Policy -URLName 'ConfigurationPolicies' -PolicyTypeName 'Device Configuration' -DefinitionIndex $DefinitionIndex -IncludeCompareData)) {
                if ($Setting.ValueKind -eq 'Group') { continue }
                $Entry = $null
                if (-not $Settings.TryGetValue($Setting.SettingId, [ref]$Entry)) {
                    $Entry = @{
                        Name       = $Setting.SettingName
                        Category   = $Setting.Category
                        Display    = [System.Collections.Generic.List[string]]::new()
                        Values     = [System.Collections.Generic.List[string]]::new()
                        ItemKeys   = [System.Collections.Generic.List[string]]::new()
                        IsList     = $Setting.ValueKind -eq 'List'
                        Comparable = $true
                    }
                    $Settings[$Setting.SettingId] = $Entry
                } else {
                    $Entry.IsList = $true
                }
                if (-not $Setting.Comparable) { $Entry.Comparable = $false }
                $Entry.Display.Add($Setting.Value)
                $Entry.Values.AddRange($Setting.CompareValues)
                if ($null -ne $Setting.ItemKey) {
                    $Entry.IsList = $true
                    $Entry.ItemKeys.Add($Setting.ItemKey)
                }
            }
            # Setting ids are data: a key named 'keys' or 'values' shadows the dictionary property, so enumerate
            foreach ($Pair in $Settings.GetEnumerator()) {
                $Entry = $Pair.Value
                $Entry.Text = $Entry.Display -join ', '
                # Inside a repeatable group the whole item has to match, everywhere else the raw values, in any order
                $Entry.SortedValues = $Entry.Values.ToArray()
                $Entry.SortedKeys = $Entry.ItemKeys.ToArray()
                [Array]::Sort($Entry.SortedValues, [System.StringComparer]::Ordinal)
                [Array]::Sort($Entry.SortedKeys, [System.StringComparer]::Ordinal)
            }
            $Source.Settings = $Settings
            $Source.Policy = $null
        }

        $Rows = [System.Collections.Generic.List[object]]::new()
        for ($Index = 0; $Index -lt $Sources.Count; $Index++) {
            $Template = $Sources[$Index]
            if (-not $Template.IsTemplate) { break }
            for ($OtherIndex = $Index + 1; $OtherIndex -lt $Sources.Count; $OtherIndex++) {
                $Other = $Sources[$OtherIndex]
                foreach ($Pair in $Template.Settings.GetEnumerator()) {
                    $SettingId = $Pair.Key
                    $Entry = $Pair.Value
                    $OtherEntry = $null
                    if (-not $Other.Settings.TryGetValue($SettingId, [ref]$OtherEntry)) { continue }

                    $Same = if ($Entry.SortedKeys.Count -gt 0 -or $OtherEntry.SortedKeys.Count -gt 0) {
                        [System.Linq.Enumerable]::SequenceEqual($Entry.SortedKeys, $OtherEntry.SortedKeys, [System.StringComparer]::Ordinal)
                    } else {
                        [System.Linq.Enumerable]::SequenceEqual($Entry.SortedValues, $OtherEntry.SortedValues, [System.StringComparer]::Ordinal)
                    }

                    $Status = if (-not ($Entry.Comparable -and $OtherEntry.Comparable)) {
                        'Review'
                    } elseif ($Same) {
                        'Duplicate'
                    } elseif ($Entry.IsList -or $OtherEntry.IsList) {
                        'Review'
                    } else {
                        'Conflict'
                    }

                    $Rows.Add([PSCustomObject]@{
                            Status            = $Status
                            SettingName       = $Entry.Name
                            Category          = $Entry.Category
                            SettingId         = $SettingId
                            Template          = $Template.Name
                            TemplateValue     = $Entry.Text
                            OtherPolicy       = $Other.Name
                            OtherPolicyType   = if ($Other.IsTemplate) { 'Selected template' } else { 'Tenant policy' }
                            OtherValue        = $OtherEntry.Text
                            OtherAssignment   = $Other.Assignment
                            OtherExclude      = $Other.Exclude
                            WillBeOverwritten = (-not $Other.IsTemplate) -and $Other.Id -eq $Template.OverwritesId
                            OtherPolicyId     = $Other.Id
                        })
                }
            }
        }

        $Body = @{
            Results  = @($Rows | Sort-Object -Property @{ Expression = { $StatusOrder[$_.Status] } }, SettingName, Template, OtherPolicy)
            Metadata = @{
                TemplatesChecked = $TemplateIds.Count
                PoliciesChecked  = $PolicyCount
                OverwriteTargets = @($OverwriteTargets)
            }
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Severity = if ([int]$StatusCode -ge 500) { 'Error' } else { 'Warning' }
        Write-LogMessage -API 'IntuneConflictCheck' -tenant $TenantFilter -headers $Request.Headers -message "Failed to check Intune templates for conflicts: $($_.Exception.Message)" -sev $Severity -LogData (Get-CippException -Exception $_)
        $Body = @{ Results = Get-NormalizedError -Message $_.Exception.Message }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
