function Get-CIPPBaseline {
    <#
    .SYNOPSIS
        Returns baselines reconstructed from their source-of-truth rows.
    .DESCRIPTION
        There is no baseline blob. A baseline is reassembled on read (design doc §4.1/§13.3):
        the BaselineRollouts row carries the baseline-level data (name, description,
        exclusions, alert destinations, ordered stage definitions), and the Baseline delta
        rows carry every standard's configuration, scope, stage membership, and action posture.
        Assignment derives from the delta scopes. Per-stage occupancy and per-tenant stage
        progress come from BaselineRolloutState; an assigned tenant without a state row sits
        in stage 1 with no entry time until the graduation pass stores one.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $ID,
        # Editor/display reads only: resolve identity-carrying template ids to
        # {label, value} option objects. NEVER set on engine-pipeline reads
        # (work items, alignment, graduation) - those need the raw stored values
        # for rendering, prepare lookups and conflict fingerprints.
        [switch]$ResolveIdentityLabels
    )

    $RolloutTable = Get-CippTable -tablename 'BaselineRollouts'
    $Filter = "PartitionKey eq 'rollout'"
    if ($ID) {
        $SafeID = ConvertTo-CIPPODataFilterValue -Value $ID
        $Filter = "PartitionKey eq 'rollout' and RowKey eq '$SafeID'"
    }
    $RolloutRows = Get-CIPPAzDataTableEntity @RolloutTable -Filter $Filter
    if (-not $RolloutRows) { return }

    $RepoTable = Get-CippTable -tablename 'CommunityRepos'
    $Repos = @(Get-CIPPAzDataTableEntity @RepoTable -Filter "PartitionKey eq 'CommunityRepos'")

    $DeltaTable = Get-CippTable -tablename 'Baselines'
    $StateTable = Get-CippTable -tablename 'BaselineRolloutState'

    $AllDefinitions = @()
    try { $AllDefinitions = @(Get-CIPPBaselineDefinition) } catch { Write-Information "Get-CIPPBaseline: definition lookup failed: $($_.Exception.Message)" }
    $MultiIdentityVariables = @{}
    foreach ($Definition in $AllDefinitions) {
        if ($Definition.multiple -eq $true -and $Definition.instanceIdentity) {
            $MultiIdentityVariables[$Definition.name] = "$($Definition.instanceIdentity)"
        }
    }
    $IdentityDefinitions = @{}
    if ($ResolveIdentityLabels) {
        foreach ($Definition in $AllDefinitions) {
            if (-not $Definition.instanceIdentity) { continue }
            $IdentityType = "$($Definition.variables.$($Definition.instanceIdentity).type)"
            if ($IdentityType -in @('autoComplete', 'select')) {
                $IdentityDefinitions[$Definition.name] = @{
                    Variable  = $Definition.instanceIdentity
                    Partition = "$($Definition.identity.partition ?? $Definition.remediate.executor)"
                    NameField = "$($Definition.identity.nameField ?? 'displayName')"
                }
            }
        }
    }
    $TemplateNameMaps = @{}
    $ResolveTemplateName = {
        param($Partition, $Id, $NameField)
        if (-not $Partition -or -not $Id) { return $null }
        if ([string]::IsNullOrWhiteSpace($NameField)) { $NameField = 'displayName' }
        $MapKey = "$Partition|$NameField"
        if (-not $TemplateNameMaps.ContainsKey($MapKey)) {
            $Map = @{}
            try {
                $TemplatesTable = Get-CippTable -tablename 'templates'
                $SafePartition = ConvertTo-CIPPODataFilterValue -Value $Partition
                foreach ($TemplateRow in @(Get-CIPPAzDataTableEntity @TemplatesTable -Filter "PartitionKey eq '$SafePartition'")) {
                    $TemplateName = $(try { ($TemplateRow.JSON | ConvertFrom-Json).$NameField } catch { $null })
                    if ($TemplateName) {
                        $Map["$($TemplateRow.RowKey)"] = $TemplateName
                        if ($TemplateRow.GUID) { $Map["$($TemplateRow.GUID)"] = $TemplateName }
                    }
                }
            } catch {
                Write-Information "Get-CIPPBaseline: template name lookup for $Partition failed: $($_.Exception.Message)"
            }
            $TemplateNameMaps[$MapKey] = $Map
        }
        $TemplateNameMaps[$MapKey]["$Id"]
    }
    $EnrichIdentityVariable = {
        param($InstanceKey, $Variables)
        if (-not $ResolveIdentityLabels) { return $Variables }
        $Identity = $IdentityDefinitions[(($InstanceKey) -split '#')[0]]
        if ($Identity -and $Variables.PSObject.Properties[$Identity.Variable]) {
            $RawId = $Variables.$($Identity.Variable)
            $RawId = $RawId.value ?? $RawId
            if ($RawId) {
                $Label = (& $ResolveTemplateName $Identity.Partition "$RawId" $Identity.NameField) ?? "$RawId"
                $Variables.$($Identity.Variable) = [PSCustomObject]@{ label = $Label; value = "$RawId" }
            }
        }
        $Variables
    }


    $InstanceId = {
        param($Seed)
        $Hash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes("$Seed"))
        ([System.Convert]::ToHexString($Hash)).Substring(0, 8).ToLower()
    }


    $ExpandDeltaConfigs = {
        param($Delta)
        $BaseName = (($Delta.standardName) -split '#')[0]
        $Variables = $(try { $Delta.expectedValue | ConvertFrom-Json } catch { [PSCustomObject]@{} }) ?? [PSCustomObject]@{}
        $IdentityVariable = $MultiIdentityVariables[$BaseName]
        $NewConfig = {
            param($InstanceKey, $ConfigVariables)
            [PSCustomObject]@{
                standard         = $BaseName
                instance         = "$InstanceKey"
                variables        = (& $EnrichIdentityVariable $InstanceKey $ConfigVariables)
                remediateEnabled = [bool]$Delta.remediateEnabled
                alertEnabled     = [bool]$Delta.alertEnabled
                alertOnRemediate = [bool]$Delta.alertOnRemediate
            }
        }
        # Plain assignment, not an if-EXPRESSION: collecting pipeline output unrolls a
        # single-element array to its bare value, which would read as 'already upgraded'.
        $RawIdentity = $null
        if ($IdentityVariable) { $RawIdentity = $Variables.$IdentityVariable }
        if ($RawIdentity -is [array]) {
            $IdentityValues = @($RawIdentity | ForEach-Object { "$($_.value ?? $_)" } | Where-Object { $_ } | Select-Object -Unique)
            if ($IdentityValues.Count -gt 0) {
                $FannedOut = foreach ($IdentityValue in $IdentityValues) {
                    $InstanceVariables = [ordered]@{}
                    foreach ($Property in $Variables.PSObject.Properties) { $InstanceVariables[$Property.Name] = $Property.Value }
                    $InstanceVariables[$IdentityVariable] = $IdentityValue
                    & $NewConfig ('{0}#m{1}' -f $BaseName, (& $InstanceId $IdentityValue)) ([PSCustomObject]$InstanceVariables)
                }
                return [PSCustomObject]@{ Configs = @($FannedOut); FannedOut = $true }
            }
        }
        [PSCustomObject]@{ Configs = @((& $NewConfig $Delta.standardName $Variables)); FannedOut = $false }
    }

    # Tenant + group context for assignment expansion and display names.
    $AllTenants = @()
    try { $AllTenants = @(Get-Tenants) } catch { Write-Information "Get-CIPPBaseline: tenant list lookup failed: $($_.Exception.Message)" }
    $Groups = @()
    try { $Groups = @(Get-TenantGroups) } catch { Write-Information "Get-CIPPBaseline: tenant group lookup failed: $($_.Exception.Message)" }
    $TenantNames = @{}
    foreach ($Tenant in $AllTenants) {
        if ($Tenant.defaultDomainName) { $TenantNames[$Tenant.defaultDomainName] = $Tenant.displayName }
    }
    # Stored tenant values are customerIds, or domains on older saves: both read as the current default domain.
    $TenantLookup = Get-CIPPTenantLookup -Tenants $AllTenants

    foreach ($RolloutRow in $RolloutRows) {
        # One corrupted baseline must never take down the whole list: log and show the rest.
        try {
            $GUID = $RolloutRow.RowKey
            $StageDefinitions = @($RolloutRow.Stages | ConvertFrom-Json -ErrorAction Stop)
            $ExcludedTenants = @()
            try { if ($RolloutRow.excludedTenants) { $ExcludedTenants = @($RolloutRow.excludedTenants | ConvertFrom-Json) } } catch { }
            # Expand a stored group Id to its member domains, same as assignment scopes. Raw
            # values (including group Ids) stay in $ExcludedTenants for the exclusions display.
            $ExpandedExcludedTenants = @($ExcludedTenants | ForEach-Object {
                    $Value = $_
                    $Group = $Groups | Where-Object { $_.Id -eq $Value } | Select-Object -First 1
                    if ($Group) { $Group.Members.defaultDomainName } else { $TenantLookup["$Value"].defaultDomainName ?? $Value }
                } | Select-Object -Unique)

            # The standards per stage come from the delta rows for this baseline.
            $SafeGuid = ConvertTo-CIPPODataFilterValue -Value $GUID
            $Deltas = @(Get-CIPPAzDataTableEntity @DeltaTable -Filter "PartitionKey eq 'standardItem' and templateId eq '$SafeGuid'")

            $StageNumber = 0
            $Stages = foreach ($StageDefinition in $StageDefinitions) {
                $StageNumber++
                $CurrentNumber = $StageNumber
                # One delta exists per scope; a stage's standards are the unique instance keys.
                $StageDeltas = @($Deltas | Where-Object { [int]$_.stage -eq $CurrentNumber } | Sort-Object -Property standardName -Unique)

                $Expansions = @($StageDeltas | ForEach-Object { & $ExpandDeltaConfigs $_ })
                $StageConfigs = [System.Collections.Generic.List[object]]::new()
                $SeenInstances = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($Expansion in @($Expansions.Where({ -not $_.FannedOut })) + @($Expansions.Where({ $_.FannedOut }))) {
                    foreach ($Config in $Expansion.Configs) {
                        if ($SeenInstances.Add("$($Config.instance)")) { $StageConfigs.Add($Config) }
                    }
                }
                [PSCustomObject]@{
                    name            = $StageDefinition.name
                    logic           = $StageDefinition.logic
                    conditions      = @(@($StageDefinition.conditions).Where({ $_.type }))
                    conditionGroups = @(foreach ($Group in @($StageDefinition.conditionGroups)) {
                            $GroupConditions = @(@($Group.conditions).Where({ $_.type }))
                            if ($GroupConditions.Count -gt 0) { [PSCustomObject]@{ logic = $Group.logic ?? 'and'; conditions = $GroupConditions } }
                        })
                    # Enumerated explicitly: member access on an empty array yields a lone $null.
                    standards       = @($StageConfigs | ForEach-Object { $_.instance })
                    standardsConfig = @($StageConfigs)
                }
            }
            $Stages = @($Stages)

            # Assignment derives from the delta scopes: unique (scope, scopeId) pairs.
            # scopeId is the stable key (group ID / tenant domain); scopeName is for display.
            $AssignmentScopes = @($Deltas | ForEach-Object {
                    if ($_.scope -eq 'tenant') {
                        $Domain = $TenantLookup["$($_.scopeId)"].defaultDomainName ?? $_.scopeId
                        [PSCustomObject]@{ scope = $_.scope; scopeId = $Domain; scopeName = $Domain }
                    } else {
                        # A group keeps its ID through a rename, so its current name wins over the one saved with the baseline
                        $ScopeId = $_.scopeId
                        $CurrentName = if ($_.scope -eq 'group') { $Groups.Where({ $_.Id -eq $ScopeId }, 'First')[0].Name }
                        [PSCustomObject]@{ scope = $_.scope; scopeId = $ScopeId; scopeName = ($CurrentName ?? $_.scopeName ?? $ScopeId) }
                    }
                } | Sort-Object -Property scope, scopeId -Unique)
            $AssignedTenants = @($AssignmentScopes | ForEach-Object {
                    if ($_.scope -eq 'allTenants') { 'AllTenants' } else { $_.scopeName }
                } | Where-Object { $_ } | Select-Object -Unique)
            # The editor restores the tenant selector from the selections stored verbatim at
            # save time (assignedTo/excludedTo). Baselines saved before those columns existed
            # fall back to selector-shaped options rebuilt from the delta scopes.
            $AssignedTo = @()
            try { if ($RolloutRow.assignedTo) { $AssignedTo = @($RolloutRow.assignedTo | ConvertFrom-Json -ErrorAction Stop) } } catch { }
            $ExcludedTo = @()
            try { if ($RolloutRow.excludedTo) { $ExcludedTo = @($RolloutRow.excludedTo | ConvertFrom-Json -ErrorAction Stop) } } catch { }
            foreach ($Option in @($AssignedTo) + @($ExcludedTo)) {
                $Tenant = $TenantLookup["$($Option.value)"]
                if ($Tenant -and $Option.value -ne $Tenant.defaultDomainName) {
                    $Option.value = $Tenant.defaultDomainName
                    $Option.label = '{0} ({1})' -f $Tenant.displayName, $Tenant.defaultDomainName
                }
                if ($Option.type -eq 'Group') {
                    $GroupName = $Groups.Where({ $_.Id -eq $Option.value }, 'First')[0].Name
                    if ($GroupName) { $Option.label = $GroupName }
                }
            }
            $Assignments = @($AssignmentScopes | ForEach-Object {
                    if ($_.scope -eq 'allTenants') {
                        [PSCustomObject]@{ value = 'AllTenants'; label = '*All Tenants* (AllTenants)'; type = 'Tenant' }
                    } elseif ($_.scope -eq 'group') {
                        [PSCustomObject]@{ value = $_.scopeId; label = $_.scopeName; type = 'Group' }
                    } else {
                        $Label = if ($TenantNames[$_.scopeId]) { '{0} ({1})' -f $TenantNames[$_.scopeId], $_.scopeId } else { $_.scopeId }
                        [PSCustomObject]@{ value = $_.scopeId; label = $Label; type = 'Tenant' }
                    }
                })

            $UniqueStandards = @($Deltas.standardName | ForEach-Object { ($_ -split '#')[0] } | Select-Object -Unique)

            # Posture summary: multiple stages = Staged; otherwise Remediate/Report from the deltas.
            $RemediationPosture = if ($Stages.Count -gt 1) {
                'Staged'
            } elseif (@($Deltas.Where({ -not [bool]$_.remediateEnabled })).Count -gt 0) {
                'Report'
            } else {
                'Remediate'
            }

            # Builds one tenant state entry (explicit rollout state or the stage-1 default).
            $NewState = {
                param($TenantDomain, $CurrentStage, $EnteredStageAt)
                # CIPP stores time as unix seconds. Normalize whatever the column holds
                # (Azure hands datetime columns back as DateTimeOffset) to unix.
                $EnteredStageAt = if ($EnteredStageAt -is [System.DateTimeOffset]) {
                    $EnteredStageAt.ToUnixTimeSeconds()
                } elseif ($EnteredStageAt -is [datetime]) {
                    ([System.DateTimeOffset]$EnteredStageAt.ToUniversalTime()).ToUnixTimeSeconds()
                } elseif ("$EnteredStageAt") {
                    [int64]$EnteredStageAt
                } else { $null }
                $NextStageDef = if ($CurrentStage -lt $Stages.Count) { $Stages[$CurrentStage] } else { $null }
                # A tenant outside the group an AND condition set requires cannot be moved into the
                # stage until it joins - unless another set (say a lone manual approval) is open to it.
                $Sets = @(@([PSCustomObject]@{ logic = $NextStageDef.logic; conditions = @($NextStageDef.conditions) }) + @($NextStageDef.conditionGroups)).Where({ $_ -and @($_.conditions).Where({ $_ }).Count -gt 0 })
                $GroupBlocked = $Sets.Count -gt 0
                # A stage saved before conditions were required can only be reached by a manual move.
                $ManualAdvance = $null -ne $NextStageDef -and $Sets.Count -eq 0
                foreach ($Set in $Sets) {
                    $SetBlocked = $false
                    if ($Set.logic -ne 'or') {
                        foreach ($Condition in @($Set.conditions).Where({ $_.type -eq 'group' })) {
                            $GroupKey = "$($Condition.group.value ?? $Condition.group)"
                            $Group = $Groups.Where({ $_.Id -eq $GroupKey -or $_.Name -eq $GroupKey }, 'First')[0]
                            if (@($Group.Members.defaultDomainName) -notcontains $TenantDomain) { $SetBlocked = $true }
                        }
                    }
                    if ($SetBlocked) { continue }
                    $GroupBlocked = $false
                    if (@($Set.conditions).Where({ $_.type -eq 'manual' }).Count -gt 0) { $ManualAdvance = $true }
                }
                $TimeCondition = @(foreach ($Set in $Sets) { @($Set.conditions) }).Where({ $_.type -eq 'time' }, 'First')[0]
                $EstimatedAdvanceAt = if ($TimeCondition -and $EnteredStageAt) {
                    $Multiplier = if ($TimeCondition.unit -eq 'weeks') { 7 } else { 1 }
                    $EnteredStageAt + ([int64]$TimeCondition.days * $Multiplier * 86400)
                } else { $null }
                [PSCustomObject]@{
                    tenantFilter       = $TenantDomain
                    customerId         = $TenantLookup[$TenantDomain].customerId
                    tenantName         = $TenantNames[$TenantDomain] ?? $TenantDomain
                    currentStage       = $CurrentStage
                    totalStages        = $Stages.Count
                    stageName          = $Stages[$CurrentStage - 1].name
                    enteredStageAt     = $EnteredStageAt
                    nextStage          = $NextStageDef
                    nextStageName      = $NextStageDef.name
                    estimatedAdvanceAt = $EstimatedAdvanceAt
                    groupBlocked       = $GroupBlocked
                    manualAdvance      = $ManualAdvance
                }
            }

            # Explicit rollout state rows for this baseline. 'Exported Template' is the
            # community-export assignment placeholder - it shows in the editor's tenant
            # selector so the operator knows to re-assign, but it is never a runnable
            # tenant: no state, no work items, no resolved rows.
            $StateRows = Get-CIPPAzDataTableEntity @StateTable -Filter "PartitionKey eq '$SafeGuid'"
            $TenantStates = [System.Collections.Generic.List[object]]::new()

            # Groups expand by ID so renames never detach members.
            $AssignedDomains = foreach ($Assignment in $AssignmentScopes) {
                if ($Assignment.scope -eq 'allTenants') {
                    $AllTenants.defaultDomainName
                } elseif ($Assignment.scope -eq 'group') {
                    ($Groups | Where-Object { $_.Id -eq $Assignment.scopeId } | Select-Object -First 1).Members.defaultDomainName
                } elseif ($TenantLookup.ContainsKey("$($Assignment.scopeId)")) {
                    $Assignment.scopeId
                }
            }
            $AssignedDomains = @($AssignedDomains | Where-Object { $_ -and $_ -ne 'Exported Template' -and $ExpandedExcludedTenants -notcontains $_ } | Select-Object -Unique)

            # customerId-keyed rows first: they win over a row an older save keyed by domain.
            foreach ($State in @($StateRows | Sort-Object -Property { $TenantLookup["$($_.RowKey)"].customerId -ne "$($_.RowKey)" })) {
                $Domain = $TenantLookup["$($State.RowKey)"].defaultDomainName ?? "$($State.RowKey)"
                # A state row outlives its assignment: it only counts while the tenant is still assigned.
                if ($AssignedDomains -notcontains $Domain) { continue }
                if ($TenantStates.tenantFilter -contains $Domain) { continue }
                $TenantStates.Add((& $NewState $Domain ([int]($State.currentStage ?? 1)) $State.enteredStageAt))
            }

            # An assigned tenant without a state row is in stage 1; the graduation pass stores its entry time.
            foreach ($Domain in $AssignedDomains) {
                if ($TenantStates.tenantFilter -notcontains $Domain) {
                    $TenantStates.Add((& $NewState $Domain 1 $null))
                }
            }

            # Occupancy: tenants per stage plus the earliest upcoming time-based advance.
            $StageNumber = 0
            $Occupancy = foreach ($Stage in $Stages) {
                $StageNumber++
                $CurrentNumber = $StageNumber
                $InStage = @(@($TenantStates).Where({ $_.currentStage -eq $CurrentNumber }))
                $NextAdvanceAt = ($InStage.estimatedAdvanceAt | Where-Object { $_ } | Sort-Object | Select-Object -First 1)
                [PSCustomObject]@{
                    stage          = $CurrentNumber
                    name           = $Stage.name
                    standardsCount = @($Stage.standards).Count
                    tenants        = @($InStage.tenantName)
                    nextAdvanceAt  = $NextAdvanceAt
                }
            }

            $IsRepoSource = Test-CIPPRepoSource -Source $RolloutRow.Source
            [PSCustomObject]@{
                GUID               = $GUID
                templateName       = $RolloutRow.templateName
                baselineName       = $RolloutRow.templateName
                description        = $RolloutRow.description
                assignedTenants    = $AssignedTenants
                # @() not $(): a subexpression unrolls a one-item list into a bare object, which
                # the table then flattens into "Exclusions - Label" columns that go blank as soon
                # as a second entry exists (#771). Always ship a real array.
                assignments        = @(if ($AssignedTo.Count -gt 0) { $AssignedTo } else { $Assignments })
                exclusions         = @(if ($ExcludedTo.Count -gt 0) { $ExcludedTo } else { $ExcludedTenants | ForEach-Object { [PSCustomObject]@{ label = $_; value = $_ } } })
                excludedTenants    = $ExpandedExcludedTenants
                alertEmails        = $RolloutRow.alertEmails
                alertWebhookUrl    = $RolloutRow.alertWebhookUrl
                disableAlerts      = [bool]$RolloutRow.disableAlerts
                disableScheduledRuns = [bool]$RolloutRow.disableScheduledRuns
                source             = $(if ($IsRepoSource) { $RolloutRow.Source } else { $null })
                isSynced           = ($IsRepoSource -and ![string]::IsNullOrEmpty($RolloutRow.SHA))
                sourceUrl          = $(if ($IsRepoSource) { Get-CIPPTemplateSourceUrl -Source $RolloutRow.Source -SourcePath $RolloutRow.SourcePath -Repos $Repos } else { $null })
                hasLocalChanges    = $(if ($IsRepoSource) { [bool]$RolloutRow.LocalChanges } else { $null })
                isManaged          = ![string]::IsNullOrEmpty($RolloutRow.ManagedId)
                managedId          = $RolloutRow.ManagedId
                managedVersion     = $RolloutRow.ManagedVersion
                managedKind        = $RolloutRow.ManagedKind
                managedRequestId   = $RolloutRow.ManagedRequestId
                standardsCount     = $UniqueStandards.Count
                stageNames         = @($Stages.name)
                stages             = $Stages
                remediationPosture = $RemediationPosture
                updatedAt          = $(if ($RolloutRow.updatedAt -is [System.DateTimeOffset]) { $RolloutRow.updatedAt.ToUnixTimeSeconds() } else { $RolloutRow.updatedAt })
                updatedBy          = $RolloutRow.updatedBy
                occupancy          = @($Occupancy)
                tenantStates       = @($TenantStates | Sort-Object -Property @{Expression = 'currentStage'; Descending = $true }, tenantName)
            }
        } catch {
            Write-LogMessage -API 'Baselines' -message "Skipped baseline $($RolloutRow.RowKey) ($($RolloutRow.templateName)) - failed to reconstruct it: $($_.Exception.Message)" -Sev 'Warning'
        }
    }
}
