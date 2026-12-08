function Get-CIPPTenantAlignment {
    <#
    .SYNOPSIS
        Gets tenant alignment data for standards compliance
    .DESCRIPTION
        This function calculates tenant alignment percentages against standards templates.
        It processes all standard templates and compares them against tenant standards data.
    .PARAMETER TenantFilter
        The tenant to get alignment data for. If not specified, processes all tenants.
    .PARAMETER TemplateId
        Optional specific template GUID to check alignment for. If not specified, processes all templates.
    .FUNCTIONALITY
        Internal
    .EXAMPLE
        Get-CIPPTenantAlignment -TenantFilter "contoso.onmicrosoft.com"
    .EXAMPLE
        Get-CIPPTenantAlignment -TenantFilter "contoso.onmicrosoft.com" -TemplateId "12345-67890-abcdef"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [string]$TenantFilter,

        [Parameter(Mandatory = $false)]
        [string]$TemplateId
    )
    $TemplateTable = Get-CippTable -tablename 'templates'
    $TemplateFilter = "PartitionKey eq 'StandardsTemplateV2'"
    $TenantGroups = Get-TenantGroups

    try {
        # Get all standard templates
        $Templates = (Get-CIPPAzDataTableEntity @TemplateTable -Filter $TemplateFilter) | ForEach-Object {
            $JSON = $_.JSON
            try {
                $RowKey = $_.RowKey
                if ([string]::IsNullOrWhiteSpace($JSON)) { return }
                $Data = $JSON | ConvertFrom-Json -Depth 100 -ErrorAction Stop
            } catch {
                Write-Warning "$($RowKey) standard could not be loaded: $($_.Exception.Message)"
                return
            }
            if ($Data) {
                $Data | Add-Member -NotePropertyName 'GUID' -NotePropertyValue $_.GUID -Force
                $Data
            }
        }

        if (-not $Templates) {
            Write-Warning 'No templates found matching the criteria'
            return @()
        }

        # Get standards comparison data
        $StandardsTable = Get-CippTable -TableName 'CippStandardsReports'
        #this if statement is to bring down performance when running scheduled checks, we have to revisit this to a better query due to the extreme size this can get.
        if ($TenantFilter) {
            $filter = "PartitionKey eq '$TenantFilter'"
        } else {
            $filter = "PartitionKey ne 'StandardReport' and PartitionKey ne ''"
        }
        $AllStandards = Get-CIPPAzDataTableEntity @StandardsTable -Filter $filter

        # Filter by tenant if specified
        $Standards = if ($TenantFilter) {
            $AllStandards
        } else {
            $Tenants = Get-Tenants -IncludeErrors
            $AllStandards | Where-Object { $_.PartitionKey -in $Tenants.defaultDomainName }
        }
        $TagTemplates = Get-CIPPAzDataTableEntity @TemplateTable -Filter "PartitionKey eq 'IntuneTemplate'"
        # Build a hashtable indexed by Package for O(1) tag lookup
        $TemplatesByPackage = @{}
        foreach ($t in $TagTemplates) {
            if ($t.Package) {
                if (-not $TemplatesByPackage.ContainsKey($t.Package)) {
                    $TemplatesByPackage[$t.Package] = [System.Collections.Generic.List[object]]::new()
                }
                $TemplatesByPackage[$t.Package].Add($t)
            }
        }
        $CATagTemplates = Get-CIPPAzDataTableEntity @TemplateTable -Filter "PartitionKey eq 'CATemplate'"
        $CATemplatesByPackage = @{}
        foreach ($t in $CATagTemplates) {
            if ($t.Package) {
                if (-not $CATemplatesByPackage.ContainsKey($t.Package)) {
                    $CATemplatesByPackage[$t.Package] = [System.Collections.Generic.List[object]]::new()
                }
                $CATemplatesByPackage[$t.Package].Add($t)
            }
        }
        # Every id a standards template can legitimately reference for each template type: the
        # RowKey, the GUID column (the picker surfaces that one) and the bare guid of a built-in
        # '<guid>.<Type>.json' row. A reference that matches none of these points at a template that
        # was deleted, and its standard can never get a report row - it would sit at NOT FOUND
        # forever with nothing naming the culprit.
        function Get-TemplateIdSet {
            param($Rows)
            $Set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($Row in @($Rows)) {
                if ($Row.RowKey) {
                    [void]$Set.Add([string]$Row.RowKey)
                    if ($Row.RowKey -match '^([0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})\.') { [void]$Set.Add($Matches[1]) }
                }
                if ($Row.GUID) { [void]$Set.Add([string]$Row.GUID) }
            }
            return , $Set
        }
        $KnownIntuneTemplateIds = Get-TemplateIdSet -Rows $TagTemplates
        $KnownCATemplateIds = Get-TemplateIdSet -Rows $CATagTemplates
        $KnownReusableTemplateIds = Get-TemplateIdSet -Rows (Get-CIPPAzDataTableEntity @TemplateTable -Filter "PartitionKey eq 'IntuneReusableSettingTemplate'")
        function Get-MissingTemplateMessage {
            param([string]$Kind, $Reference, [System.Collections.Generic.HashSet[string]]$KnownIds)
            $Id = [string]$Reference.value
            if ([string]::IsNullOrWhiteSpace($Id) -or $KnownIds.Contains($Id)) { return $null }
            $Name = if ($Reference.label) { "'$($Reference.label)' " } else { '' }
            return "$Kind template $Name($Id) no longer exists in the template library. Remove it from this standards template or select the template again."
        }
        # Build tenant standards data structure
        $tenantData = @{}
        foreach ($Standard in $Standards) {
            $FieldName = $Standard.RowKey
            $FieldValue = $Standard.Value
            $Tenant = $Standard.PartitionKey

            # Process field value
            if ($FieldValue -is [System.Boolean]) {
                $FieldValue = [bool]$FieldValue
            } else {
                try {
                    $FieldValue = ConvertFrom-Json -Depth 5 -InputObject $FieldValue -ErrorAction Stop
                } catch {
                    $FieldValue = [string]$FieldValue
                }
            }

            if (-not $Tenant) { continue }
            if (-not $tenantData.ContainsKey($Tenant)) {
                $tenantData[$Tenant] = @{}
            }
            $tenantData[$Tenant][$FieldName] = @{
                Value            = $FieldValue
                LastRefresh      = $Standard.TimeStamp.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                LicenseAvailable = $Standard.LicenseAvailable
                CurrentValue     = $Standard.CurrentValue
                ExpectedValue    = $Standard.ExpectedValue
            }
        }
        $TenantStandards = $tenantData

        $Results = [System.Collections.Generic.List[object]]::new()
        $TenantDriftStatusesCache = @{}

        # Process each template against all tenants
        foreach ($Template in $Templates) {
            $TemplateStandards = $Template.standards
            if (-not $TemplateStandards) {
                continue
            }

            # Check if template has tenant assignments (scope)
            $TemplateAssignedTenants = @()
            $AppliestoAllTenants = $false

            # Build excluded tenants list (mirrors Get-CIPPStandards logic, including group expansion)
            $ExcludedTenantValues = [System.Collections.Generic.List[string]]::new()
            if ($Template.excludedTenants) {
                $ExcludeList = if ($Template.excludedTenants -is [System.Collections.IEnumerable] -and -not ($Template.excludedTenants -is [string])) {
                    $Template.excludedTenants
                } else {
                    @($Template.excludedTenants)
                }
                foreach ($excludeItem in $ExcludeList) {
                    $ExcludeValue = $excludeItem.value
                    if ($excludeItem.type -eq 'Group') {
                        $GroupMembers = $TenantGroups | Where-Object { $_.Id -eq $ExcludeValue }
                        if ($GroupMembers -and $GroupMembers.Members) {
                            foreach ($member in $GroupMembers.Members.defaultDomainName) {
                                $ExcludedTenantValues.Add($member)
                            }
                        }
                    } else {
                        if ($ExcludeValue) { $ExcludedTenantValues.Add($ExcludeValue) }
                    }
                }
            }
            $ExcludedTenantsSet = [System.Collections.Generic.HashSet[string]]::new()
            foreach ($item in $ExcludedTenantValues) { [void]$ExcludedTenantsSet.Add($item) }

            if ($Template.tenantFilter -and $Template.tenantFilter.Count -gt 0) {
                # Extract tenant values from the tenantFilter array
                $TenantValues = [System.Collections.Generic.List[string]]::new()
                foreach ($filterItem in $Template.tenantFilter) {
                    if ($filterItem.type -eq 'Group') {
                        # Look up group members by Id (GUID in the value field)
                        $GroupMembers = $TenantGroups | Where-Object { $_.Id -eq $filterItem.value }
                        if ($GroupMembers -and $GroupMembers.Members) {
                            foreach ($member in $GroupMembers.Members.defaultDomainName) {
                                $TenantValues.Add($member)
                            }
                        }
                    } else {
                        $TenantValues.Add($filterItem.value)
                    }
                }

                if ($TenantValues -contains 'AllTenants') {
                    $AppliestoAllTenants = $true
                } elseif ($TenantValues.Count -gt 0) {
                    $TemplateAssignedTenants = @($TenantValues)
                } else {
                    # Filter was specified but resolved to no tenants (empty group) - skip this template
                    continue
                }
            } else {
                $AppliestoAllTenants = $true
            }

            $StandardsData = foreach ($StandardKey in $TemplateStandards.PSObject.Properties.Name) {
                $StandardConfig = $TemplateStandards.$StandardKey
                $StandardId = "standards.$StandardKey"

                $Actions = @()
                if ($StandardConfig.action) {
                    $Actions = $StandardConfig.action
                } elseif ($StandardConfig.Action) {
                    $Actions = $StandardConfig.Action
                } elseif ($StandardConfig.PSObject.Properties['action']) {
                    $Actions = $StandardConfig.PSObject.Properties['action'].Value
                }

                $ReportingEnabled = $false
                if ($Actions -and $Actions.Count -gt 0) {
                    $ReportingEnabled = ($Actions | Where-Object { $_.value -and ($_.value.ToLower() -eq 'report' -or $_.value.ToLower() -eq 'remediate') }).Count -gt 0
                }

                # Handle Intune templates specially
                if ($StandardKey -eq 'IntuneTemplate' -and $StandardConfig -is [array]) {
                    foreach ($IntuneTemplate in $StandardConfig) {
                        if ($IntuneTemplate.TemplateList.value) {
                            $IntuneStandardId = "standards.IntuneTemplate.$($IntuneTemplate.TemplateList.value)"
                            $IntuneActions = if ($IntuneTemplate.action) { $IntuneTemplate.action } else { @() }
                            $IntuneReportingEnabled = ($IntuneActions | Where-Object { $_.value -and ($_.value.ToLower() -eq 'report' -or $_.value.ToLower() -eq 'remediate') }).Count -gt 0
                            [PSCustomObject]@{
                                StandardId       = $IntuneStandardId
                                ReportingEnabled = $IntuneReportingEnabled
                                MissingTemplate  = Get-MissingTemplateMessage -Kind 'Intune' -Reference $IntuneTemplate.TemplateList -KnownIds $KnownIntuneTemplateIds
                            }
                        }

                        if ($IntuneTemplate.'TemplateList-Tags') {
                            foreach ($Tag in $IntuneTemplate.'TemplateList-Tags') {
                                $IntuneActions = if ($IntuneTemplate.action) { $IntuneTemplate.action } else { @() }
                                $IntuneReportingEnabled = ($IntuneActions | Where-Object { $_.value -and ($_.value.ToLower() -eq 'report' -or $_.value.ToLower() -eq 'remediate') }).Count -gt 0
                                $TagValue = if ($Tag.value) { $Tag.value } else { $Tag }
                                $TagTemplate = if ($TagValue -and $TemplatesByPackage.ContainsKey($TagValue)) { $TemplatesByPackage[$TagValue] } else { @() }
                                $TagTemplate | ForEach-Object {
                                    # RowKey, not the GUID column: the standards engine deploys tag members with
                                    # TemplateList.value = RowKey and writes the compare row under that id, so the
                                    # expected id must match it. The GUID column can be missing or stale.
                                    $TagStandardId = "standards.IntuneTemplate.$($_.RowKey)"
                                    [PSCustomObject]@{
                                        StandardId       = $TagStandardId
                                        ReportingEnabled = $IntuneReportingEnabled
                                    }
                                }
                            }
                        }
                    }
                }
                # Handle Conditional Access templates specially
                elseif ($StandardKey -eq 'ConditionalAccessTemplate' -and $StandardConfig -is [array]) {
                    foreach ($CATemplate in $StandardConfig) {
                        if ($CATemplate.TemplateList.value) {
                            $CAStandardId = "standards.ConditionalAccessTemplate.$($CATemplate.TemplateList.value)"
                            $CAActions = if ($CATemplate.action) { $CATemplate.action } else { @() }
                            $CAReportingEnabled = ($CAActions | Where-Object { $_.value -and ($_.value.ToLower() -eq 'report' -or $_.value.ToLower() -eq 'remediate') }).Count -gt 0

                            [PSCustomObject]@{
                                StandardId       = $CAStandardId
                                ReportingEnabled = $CAReportingEnabled
                                MissingTemplate  = Get-MissingTemplateMessage -Kind 'Conditional Access' -Reference $CATemplate.TemplateList -KnownIds $KnownCATemplateIds
                            }
                        }

                        if ($CATemplate.'TemplateList-Tags') {
                            foreach ($Tag in $CATemplate.'TemplateList-Tags') {
                                Write-Information "Processing CA Tag: $($Tag.value)"
                                $CAActions = if ($CATemplate.action) { $CATemplate.action } else { @() }
                                $CAReportingEnabled = ($CAActions | Where-Object { $_.value -and ($_.value.ToLower() -eq 'report' -or $_.value.ToLower() -eq 'remediate') }).Count -gt 0
                                $TagValue = if ($Tag.value) { $Tag.value } else { $Tag }
                                $TagTemplate = if ($CATemplatesByPackage.ContainsKey($TagValue)) { $CATemplatesByPackage[$TagValue] } else { @() }
                                $TagTemplate | ForEach-Object {
                                    # RowKey, not the GUID column - must match the id the standards engine
                                    # deploys with and writes the compare row under (see Intune block above)
                                    $TagStandardId = "standards.ConditionalAccessTemplate.$($_.RowKey)"
                                    [PSCustomObject]@{
                                        StandardId       = $TagStandardId
                                        ReportingEnabled = $CAReportingEnabled
                                    }
                                }
                            }
                        }
                    }
                }
                # Handle Reusable Settings templates — TemplateList is multi-select, one key per template id.
                # Match on the key alone (not truthiness): an empty template value (@()) must stay in this
                # branch and emit nothing, not fall through to the catch-all below and produce a bare
                # 'standards.ReusableSettingsTemplate' id that can never match a report row (shows as NOT FOUND).
                elseif ($StandardKey -eq 'ReusableSettingsTemplate') {
                    foreach ($RSTemplate in @($StandardConfig)) {
                        $RSActions = if ($RSTemplate.action) { $RSTemplate.action } else { @() }
                        $RSReportingEnabled = ($RSActions | Where-Object { $_.value -and ($_.value.ToLower() -eq 'report' -or $_.value.ToLower() -eq 'remediate') }).Count -gt 0
                        foreach ($RSReference in @($RSTemplate.TemplateList)) {
                            $RSTemplateId = if ($RSReference.value) { [string]$RSReference.value } else { [string]$RSReference }
                            if ($RSTemplateId) {
                                $RSLookup = if ($RSReference.value) { $RSReference } else { [PSCustomObject]@{ value = $RSTemplateId; label = $null } }
                                [PSCustomObject]@{
                                    StandardId       = "standards.ReusableSettingsTemplate.$RSTemplateId"
                                    ReportingEnabled = $RSReportingEnabled
                                    MissingTemplate  = Get-MissingTemplateMessage -Kind 'Reusable settings' -Reference $RSLookup -KnownIds $KnownReusableTemplateIds
                                }
                            }
                        }
                    }
                }
                # Handle QuarantineTemplate — each policy is keyed by hex-encoded display name
                elseif ($StandardKey -eq 'QuarantineTemplate' -and $StandardConfig -is [array]) {
                    foreach ($QTemplate in $StandardConfig) {
                        $PolicyDisplayName = if ($QTemplate.displayName.value) { $QTemplate.displayName.value } else { [string]$QTemplate.displayName }
                        if ([string]::IsNullOrWhiteSpace($PolicyDisplayName)) { continue }
                        $HexName = -join ($PolicyDisplayName.ToCharArray() | ForEach-Object { '{0:X2}' -f [int][char]$_ })
                        $QActions = if ($QTemplate.action) { $QTemplate.action } else { @() }
                        $QReportingEnabled = ($QActions | Where-Object { $_.value -and ($_.value.ToLower() -eq 'report' -or $_.value.ToLower() -eq 'remediate') }).Count -gt 0
                        [PSCustomObject]@{
                            StandardId       = "standards.QuarantineTemplate.$HexName"
                            ReportingEnabled = $QReportingEnabled
                        }
                    }
                } else {
                    [PSCustomObject]@{
                        StandardId       = $StandardId
                        ReportingEnabled = $ReportingEnabled
                    }
                }
            }

            if (-not $StandardsData) { continue }
            $MissingTemplateMessages = @{}
            foreach ($Entry in @($StandardsData)) {
                if ($Entry.PSObject.Properties['MissingTemplate'] -and $Entry.MissingTemplate -and $Entry.StandardId) {
                    $MissingTemplateMessages[[string]$Entry.StandardId] = [string]$Entry.MissingTemplate
                }
            }
            $AllStandards = @($StandardsData.StandardId | Where-Object { $_ })
            if ($AllStandards.Count -eq 0) { continue }
            $AllStandardsArray = $AllStandards
            $ReportingDisabledStandards = ($StandardsData | Where-Object { -not $_.ReportingEnabled }).StandardId
            $ReportingDisabledSet = [System.Collections.Generic.HashSet[string]]::new()
            foreach ($item in $ReportingDisabledStandards) { [void]$ReportingDisabledSet.Add($item) }
            $TemplateAssignedTenantsSet = if ($TemplateAssignedTenants.Count -gt 0) {
                $set = [System.Collections.Generic.HashSet[string]]::new()
                foreach ($item in $TemplateAssignedTenants) { [void]$set.Add($item) }
                $set
            } else { $null }

            foreach ($TenantName in $TenantStandards.Keys) {
                # Skip explicitly excluded tenants regardless of AllTenants or specific assignment
                if ($ExcludedTenantsSet.Contains($TenantName)) {
                    continue
                }
                # Check tenant scope with HashSet and cache tenant data
                if (-not $AppliestoAllTenants) {
                    if ($TemplateAssignedTenantsSet -and -not $TemplateAssignedTenantsSet.Contains($TenantName)) {
                        continue
                    }
                }

                $AllCount = $AllStandards.Count
                $LatestDataCollection = $null
                # Cache hashtable lookup
                $CurrentTenantStandards = $TenantStandards[$TenantName]
                $IsDriftTemplate = $Template.type -eq 'drift'

                # Load tenant drift deviation statuses once per tenant (used for drift score normalization)
                $TenantDriftStatuses = @{}
                if ($IsDriftTemplate) {
                    if (-not $TenantDriftStatusesCache.ContainsKey($TenantName)) {
                        try {
                            $DriftLookup ??= Get-CIPPTenantLookup
                            $DriftStates = (Get-CIPPTenantDriftState -TenantFilter $TenantName -Lookup $DriftLookup).States
                            foreach ($DriftName in $DriftStates.Keys) {
                                $TenantDriftStatuses[$DriftName] = $DriftStates[$DriftName].Status
                            }
                        } catch {
                            Write-Warning "Failed to get drift states for $TenantName $($_.Exception.Message)"
                        }
                        $TenantDriftStatusesCache[$TenantName] = $TenantDriftStatuses
                    } else {
                        $TenantDriftStatuses = $TenantDriftStatusesCache[$TenantName]
                    }
                }

                # Pre-allocate list with capacity
                $ComparisonResults = [System.Collections.Generic.List[object]]::new($AllStandardsArray.Count)

                # Use for loop instead of foreach
                for ($i = 0; $i -lt $AllStandardsArray.Count; $i++) {
                    $StandardKey = $AllStandardsArray[$i]

                    # Use HashSet for Contains
                    $IsReportingDisabled = $ReportingDisabledSet.Contains($StandardKey)
                    # Use cached tenant data

                    # A standard pointing at a deleted template never gets a report row. Say so,
                    # naming the template, instead of reporting NOT FOUND until the end of time.
                    if ($MissingTemplateMessages.ContainsKey($StandardKey)) {
                        $ComparisonResults.Add([PSCustomObject]@{
                                StandardName      = $StandardKey
                                Compliant         = $false
                                StandardValue     = $MissingTemplateMessages[$StandardKey]
                                ComplianceStatus  = if ($IsReportingDisabled) { 'Reporting Disabled' } else { 'Non-Compliant' }
                                ReportingDisabled = $IsReportingDisabled
                                LicenseAvailable  = $null
                                CurrentValue      = $MissingTemplateMessages[$StandardKey]
                                ExpectedValue     = $null
                                TemplateMissing   = $true
                            })
                        continue
                    }

                    $HasStandard = $StandardKey -and $CurrentTenantStandards.ContainsKey($StandardKey)

                    if ($HasStandard) {
                        $StandardObject = $CurrentTenantStandards[$StandardKey]
                        $Value = $StandardObject.Value

                        if ($StandardObject.LastRefresh) {
                            $RefreshTime = [DateTime]::Parse($StandardObject.LastRefresh)
                            if (-not $LatestDataCollection -or $RefreshTime -gt $LatestDataCollection) {
                                $LatestDataCollection = $RefreshTime
                            }
                        }

                        $IsCompliant = ($Value -eq $true) -or ($StandardObject.CurrentValue -and $StandardObject.CurrentValue -eq $StandardObject.ExpectedValue)
                        # Template standards record their own licence message, so trust the stored flag, not only the text.
                        $IsLicenseMissing = ($StandardObject.LicenseAvailable -eq $false) -or ($Value -is [string] -and $Value -like 'License Missing:*')

                        $ComplianceStatus = if ($IsReportingDisabled) {
                            'Reporting Disabled'
                        } elseif ($IsCompliant) {
                            'Compliant'
                        } elseif ($IsLicenseMissing) {
                            'License Missing'
                        } else {
                            'Non-Compliant'
                        }

                        $StandardValueJson = $Value | ConvertTo-Json -Depth 5 -Compress

                        $ComparisonResults.Add([PSCustomObject]@{
                                StandardName      = $StandardKey
                                Compliant         = $IsCompliant
                                StandardValue     = $StandardValueJson
                                ComplianceStatus  = $ComplianceStatus
                                ReportingDisabled = $IsReportingDisabled
                                LicenseAvailable  = $StandardObject.LicenseAvailable
                                CurrentValue      = $StandardObject.CurrentValue
                                ExpectedValue     = $StandardObject.ExpectedValue
                            })
                    } else {
                        $ComplianceStatus = if ($IsReportingDisabled) {
                            'Reporting Disabled'
                        } else {
                            'Non-Compliant'
                        }

                        $ComparisonResults.Add([PSCustomObject]@{
                                StandardName      = $StandardKey
                                Compliant         = $false
                                StandardValue     = 'NOT FOUND'
                                ComplianceStatus  = $ComplianceStatus
                                ReportingDisabled = $IsReportingDisabled
                                LicenseAvailable  = $null
                                CurrentValue      = $null
                                ExpectedValue     = $null
                            })
                    }
                }

                # Replace Where-Object with direct counting
                $CompliantStandards = 0
                $NonCompliantStandards = 0
                $LicenseMissingStandards = 0
                $ReportingDisabledStandardsCount = 0

                # Initialize deviation counts before ComparisonResults loop so standards can be counted too
                $PendingDeviationsCount = $null
                $DeniedDeviationsCount = $null
                if ($IsDriftTemplate) {
                    $PendingDeviationsCount = 0
                    $DeniedDeviationsCount = 0
                }

                foreach ($item in $ComparisonResults) {
                    $IsAcceptedDeviation = $false
                    $DeviationStatus = $null
                    if ($IsDriftTemplate -and $item.ComplianceStatus -eq 'Non-Compliant') {
                        $DeviationStatus = $TenantDriftStatuses[$item.StandardName]
                        $IsAcceptedDeviation = $DeviationStatus -in @('Accepted', 'CustomerSpecific')
                    }

                    # Update the item's compliance status and add deviation info for granular consumers
                    if ($IsAcceptedDeviation) {
                        $item.ComplianceStatus = if ($DeviationStatus -eq 'Accepted') { 'Accepted Deviation' } else { 'Customer Specific' }
                    }
                    if ($DeviationStatus) {
                        $item | Add-Member -NotePropertyName 'DeviationStatus' -NotePropertyValue $DeviationStatus -Force
                    }

                    if ($item.ComplianceStatus -in @('Compliant', 'Accepted Deviation', 'Customer Specific')) { $CompliantStandards++ }
                    elseif ($item.ComplianceStatus -eq 'Non-Compliant') {
                        $NonCompliantStandards++
                        # Count non-compliant standards as pending/denied based on drift status
                        if ($IsDriftTemplate) {
                            if (-not $DeviationStatus -or $DeviationStatus -eq 'New') {
                                $PendingDeviationsCount++
                            } elseif ($DeviationStatus -in @('Denied', 'DeniedRemediate', 'DeniedDelete')) {
                                $DeniedDeviationsCount++
                            }
                        }
                    } elseif ($item.ComplianceStatus -eq 'License Missing') { $LicenseMissingStandards++ }
                    if ($item.ReportingDisabled) { $ReportingDisabledStandardsCount++ }
                }

                # For drift templates, include all policy deviation entries from tenantDrift table in alignment score
                # Accepted/CustomerSpecific count as compliant, all others (New, Denied, etc.) count as non-compliant
                if ($IsDriftTemplate) {
                    $PolicyDeviationCompliant = 0
                    $PolicyDeviationNonCompliant = 0
                    foreach ($DriftKey in $TenantDriftStatuses.Keys) {
                        if ($DriftKey -like 'IntuneTemplates.*' -or $DriftKey -like 'ConditionalAccessTemplates.*') {
                            $DriftStatus = $TenantDriftStatuses[$DriftKey]
                            if ($DriftStatus -in @('Accepted', 'CustomerSpecific')) {
                                $PolicyDeviationCompliant++
                            } else {
                                $PolicyDeviationNonCompliant++
                                if ($DriftStatus -eq 'New') {
                                    $PendingDeviationsCount++
                                } else {
                                    $DeniedDeviationsCount++
                                }
                            }
                        }
                    }
                    $AllCount += $PolicyDeviationCompliant + $PolicyDeviationNonCompliant
                    $CompliantStandards += $PolicyDeviationCompliant
                    $NonCompliantStandards += $PolicyDeviationNonCompliant
                }

                $AlignmentPercentage = if (($AllCount - $ReportingDisabledStandardsCount) -gt 0) {
                    [Math]::Round(($CompliantStandards / ($AllCount - $ReportingDisabledStandardsCount)) * 100)
                } else {
                    0
                }

                $LicenseMissingPercentage = if ($AllCount -gt 0) {
                    [Math]::Round(($LicenseMissingStandards / $AllCount) * 100)
                } else {
                    0
                }

                $Result = [PSCustomObject]@{
                    TenantFilter             = $TenantName
                    StandardName             = $Template.templateName
                    StandardId               = $Template.GUID
                    standardType             = $Template.type
                    standardSettings         = $Template.Standards
                    driftAlertEmail          = $Template.driftAlertEmail
                    driftAlertWebhook        = $Template.driftAlertWebhook
                    driftAlertDisableEmail   = $Template.driftAlertDisableEmail
                    AlignmentScore           = $AlignmentPercentage
                    LicenseMissingPercentage = $LicenseMissingPercentage
                    CombinedScore            = $AlignmentPercentage + $LicenseMissingPercentage
                    CompliantStandards       = $CompliantStandards
                    NonCompliantStandards    = $NonCompliantStandards
                    LicenseMissingStandards  = $LicenseMissingStandards
                    TotalStandards           = $AllCount
                    ReportingDisabledCount   = $ReportingDisabledStandardsCount
                    PendingDeviationsCount   = $PendingDeviationsCount
                    DeniedDeviationsCount    = $DeniedDeviationsCount
                    LatestDataCollection     = if ($LatestDataCollection) { $LatestDataCollection } else { $null }
                    ComparisonDetails        = $ComparisonResults
                }

                $Results.Add($Result)
            }
        }

        return $Results
    } catch {
        Write-Error "Error getting tenant alignment data: $($_.Exception.Message)"
        Write-Information $_.InvocationInfo.PositionMessage
        throw
    }
}
