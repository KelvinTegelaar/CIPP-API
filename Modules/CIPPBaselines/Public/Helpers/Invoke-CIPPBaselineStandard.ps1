function Invoke-CIPPBaselineStandard {
    <#
    .SYNOPSIS
        Runs one standard instance against one tenant: read, compare, triage, remediate, persist.
    .DESCRIPTION
        The engine for a single (tenant, standard) work item from Get-CIPPBaselineWorkItems.
        Licensing is handled upstream by Start-CIPPBaselineOrchestrator. Work items arrive
        through the durable pipeline as Hashtables, so item-derived values are normalized
        before use.

        There is ONE flow. A standard whose read or write cannot be expressed declaratively
        replaces THAT PART ONLY - a prepare hook for the read, a named executor for the
        write - and the engine still owns compare, hard gaps, accepted paths, triage,
        conflict, deletion and persistence. Both are resolved by naming convention, so
        adding either never touches this file:
            remediate.executor 'Foo' -> Invoke-CIPPBaselineFoo
            delete.executor    'Foo' -> Invoke-CIPPBaselineDeleteFoo
            prepare                  -> the Get-CIPPBaseline*State function it names

        -GradeOnly reads and compares only, returning { Compliant, CurrentValue, Diff } while
        persisting NOTHING - no history events, no alignment writes, no alerts, no remediation.

        A remediation writes an optimistic Compliant + PendingVerification row. The run's
        PostExecution refreshes the written caches and then compares again; until that cache
        is newer than the write, a non-forced run leaves the pending row as it is.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        [ValidateSet('run', 'compare', 'oneoff')]$Mode = 'run',
        $TriggeredBy = 'schedule',
        [switch]$Force,
        [switch]$GradeOnly,
        $RunId
    )
    if (-not $RunId) { $RunId = [string](New-Guid).Guid }

    # Work items arrive through the durable pipeline as Hashtables, and hooks unwrap
    # option objects with PSCustomObject checks - an OrderedHashtable slips past every
    # one and stringifies into 'System.Management.Automation.OrderedHashtable'. One JSON
    # round-trip at the boundary makes every nested variable a PSCustomObject.
    if ($null -ne $Item.Variables -and $Item.Variables -isnot [System.Management.Automation.PSCustomObject]) {
        $Item.Variables = ConvertTo-Json -Depth 100 -InputObject $Item.Variables | ConvertFrom-Json
    }
    # And unwrap the pickers' option WRAPPERS ({label, value}) - single values and array
    # elements - so hooks that interpolate a variable directly get the intended value,
    # never '@{label=...; value=...}'. Plain values have no .value and pass through.
    if ($Item.Variables -is [System.Management.Automation.PSCustomObject]) {
        foreach ($VariableProperty in $Item.Variables.PSObject.Properties) {
            $VariableProperty.Value = if ($VariableProperty.Value -is [array]) {
                @($VariableProperty.Value | ForEach-Object { $_.value ?? $_ })
            } else {
                $VariableProperty.Value.value ?? $VariableProperty.Value
            }
        }
    }

    $TenantFilter = $Item.TenantFilter
    $Now = [int64]([datetimeoffset]::UtcNow.ToUnixTimeSeconds())

    # Substitutes variable values into the template's string values. A key whose value is exactly
    # the "%var%" token keeps its JSON type; omitWhenBlank drops such a key entirely so expected
    # and remediate specs stay consistent. Tenant tokens resolve last.
    $Render = {
        param($Template, $Variables)
        if ($null -eq $Template) { return $null }
        if ($Variables -is [System.Collections.IDictionary]) { $Variables = [PSCustomObject]$Variables }
        $DeclaredVariables = $Definition.variables ?? [PSCustomObject]@{}
        $Omit = [System.Collections.Generic.List[string]]::new()
        foreach ($Declared in $DeclaredVariables.PSObject.Properties) {
            if ($Declared.Value.omitWhenBlank -ne $true) { continue }
            if (-not [string]::IsNullOrEmpty("$(($Variables ?? [PSCustomObject]@{}).($Declared.Name))")) { continue }
            $Omit.Add(('%{0}%' -f $Declared.Name))
        }
        $Values = [PSCustomObject]@{}
        # An undeclared name may only fill an exact "%name%" value: embedded tokens such as
        # users/%id% belong to the executor's read record.
        $WholeOnly = [System.Collections.Generic.List[string]]::new()
        foreach ($Variable in (($Variables ?? [PSCustomObject]@{}).PSObject.Properties)) {
            if (-not $DeclaredVariables.PSObject.Properties[$Variable.Name]) { $WholeOnly.Add($Variable.Name) }
            $Value = $Variable.Value
            # The UI's pickers save option WRAPPERS ({label, value}), single or as array
            # elements. Splicing a wrapper into a write sends the object (or its
            # stringified '@{label=...}') to the API instead of the intended value.
            if ($Value -is [array]) {
                $Value = @($Value | ForEach-Object { $_.value ?? $_ })
            } else {
                $Value = $Value.value ?? $Value
            }
            # A number field is saved as a STRING ("30", not 30) - the frontend posts what the
            # input holds. Splicing that into an exact "%var%" token yields a JSON string, and
            # the compare is type-strict: expected "50" never equals a cached 50, so the
            # standard reports drift forever and remediation writes the string back. Coerce on
            # the DECLARED type so already-saved baselines are fixed too, not just new ones.
            if ("$(($Definition.variables ?? [PSCustomObject]@{}).($Variable.Name).type)" -eq 'number' -and
                $Value -is [string] -and "$Value" -match '^-?\d+(\.\d+)?$') {
                $Value = if ("$Value" -match '^-?\d+$') { [int64]"$Value" } else { [double]"$Value" }
            }
            $Values.PSObject.Properties.Add([psnoteproperty]::new($Variable.Name, $Value))
        }
        $Expanded = Expand-CIPPBaselineToken -Template $Template -Values $Values -WholeOnly $WholeOnly -Omit $Omit
        $Json = ConvertTo-Json -Compress -Depth 100 -InputObject $Expanded
        $Json = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $Json -EscapeForJson
        $Json | ConvertFrom-Json
    }

    try {
        $Definition = Get-CIPPBaselineDefinition -Name $Item.BaseName
        if (-not $Definition) { throw "No definition found for standard $($Item.BaseName)." }
        if ($Definition.package) { throw "Package standard $($Item.BaseName) must be expanded by the resolver and never executes directly." }
        $Label = $Definition.label ?? $Item.Standard

        # A disabled definition is not ready for use: the catalog hides it, and anything
        # still configured from before skips here - never compared, never written - with
        # the reason visible instead of a silent absence.
        if ($Definition.disabled -eq $true) {
            if ($GradeOnly) { return $null }
            Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "`"$Label`" is disabled (not ready for use) - skipped without comparing or changing anything. - Run $RunId" -Sev 'Info'
            $Disabled = [PSCustomObject]@{
                Item = $Item; Mode = $Mode; TriggeredBy = $TriggeredBy
                ExpectedValue = $null; CurrentValue = $null; Compliant = $false
                PendingVerification = $false; LicenseAvailable = $true
                Status = 'No Data'; Remediated = $false; Outcome = 'Skipped-Disabled'
                Diff = $null; RowDiff = @(); Manual = $null; Inheritance = @($Item.Tiers)
                AlertEvent = $null; CacheType = $null
            }
            Set-CIPPBaselineResult -Result $Disabled -Prior $null -RunId $RunId -Detail 'This standard is disabled - it is not ready for use and was skipped.'
            return $Disabled
        }

        # Definition-aware variable pass: declared defaults apply at RUN time, not just as
        # editor seeds. A blank variable would otherwise splice its raw '%token%' into the
        # expected value and grade as permanent fake drift ('%enabled%' vs true). Rules:
        # - locked variables always carry their declared value - stored data never overrides;
        # - a blank variable takes default/recommended, EXCEPT omitWhenBlank ones, where
        #   blank deliberately means 'prune the key';
        # - tenant tokens typed into variable VALUES (quarantine@%defaultdomain%) resolve
        #   here, because prepare hooks read variables directly and never pass through the
        #   $Render step that resolves them for declarative standards.
        $NormalizeVariables = {
            param($Variables)
            $Normalized = $Variables ?? [PSCustomObject]@{}
            if ($Normalized -isnot [System.Management.Automation.PSCustomObject]) {
                $Normalized = ConvertTo-Json -Depth 100 -InputObject $Normalized | ConvertFrom-Json
            }
            foreach ($DeclaredVariable in (($Definition.variables ?? [PSCustomObject]@{}).PSObject.Properties)) {
                $Spec = $DeclaredVariable.Value
                $Fallback = $Spec.default ?? $Spec.recommended
                if ($null -eq $Fallback) { continue }
                $IsBlank = [string]::IsNullOrEmpty("$($Normalized.$($DeclaredVariable.Name))")
                if ($Spec.locked -eq $true -or ($IsBlank -and $Spec.omitWhenBlank -ne $true)) {
                    if ($Normalized.PSObject.Properties[$DeclaredVariable.Name]) {
                        $Normalized.$($DeclaredVariable.Name) = $Fallback
                    } else {
                        $Normalized.PSObject.Properties.Add([psnoteproperty]::new($DeclaredVariable.Name, $Fallback))
                    }
                }
            }
            # A one-entry multi-select arrives unwrapped to a plain string, so the declaration decides it is a list.
            $MultipleVariables = @(($Definition.variables ?? [PSCustomObject]@{}).PSObject.Properties.Where({ $_.Value.multiple -eq $true }).Name)
            foreach ($VariableProperty in $Normalized.PSObject.Properties) {
                $HasToken = $VariableProperty.Value -is [string] -and $VariableProperty.Value.Contains('%')
                if ($VariableProperty.Value -is [array] -or ($HasToken -and $MultipleVariables -contains $VariableProperty.Name)) {
                    # Resolved as a JSON array element so a list variable expands to one entry per item.
                    $VariableProperty.Value = @(foreach ($Entry in @($VariableProperty.Value)) {
                            $EntryText = $Entry.value ?? $Entry
                            if ($EntryText -is [string] -and $EntryText.Contains('%')) {
                                Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text (ConvertTo-Json -Compress -InputObject @($EntryText)) -EscapeForJson | ConvertFrom-Json
                            } else {
                                $Entry
                            }
                        })
                } elseif ($HasToken) {
                    $VariableProperty.Value = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $VariableProperty.Value
                }
                # A switch or number bound to a custom variable resolves to text; compare and writes are type-strict, so convert it.
                if ($VariableProperty.Value -is [string]) {
                    $Text = $VariableProperty.Value.Trim()
                    switch ("$(($Definition.variables ?? [PSCustomObject]@{}).($VariableProperty.Name).type)") {
                        'switch' {
                            if ($Text -in @('true', '1', 'yes')) { $VariableProperty.Value = $true }
                            elseif ($Text -in @('false', '0', 'no')) { $VariableProperty.Value = $false }
                        }
                        'number' {
                            $Number = [decimal]0
                            if ([decimal]::TryParse($Text, [System.Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$Number)) {
                                # The same types ConvertFrom-Json gives a typed-in value, so compare treats both alike.
                                $VariableProperty.Value = if ($Number % 1 -eq 0 -and [Math]::Abs($Number) -le [long]::MaxValue) { [long]$Number } else { [double]$Number }
                            }
                        }
                    }
                }
            }
            $Normalized
        }
        $Item.Variables = & $NormalizeVariables $Item.Variables

        $SkipUnlicensed = {
            $Skipped = [PSCustomObject]@{
                Item                = $Item
                Mode                = $Mode
                TriggeredBy         = $TriggeredBy
                ExpectedValue       = $null
                CurrentValue        = $null
                Compliant           = $false
                PendingVerification = $false
                LicenseAvailable    = $false
                Status              = 'Skipped - No License'
                Remediated          = $false
                Outcome             = 'Skipped-License'
                Diff                = $null
                Inheritance         = @($Item.Tiers)
                AlertEvent          = $null
                CacheType           = $null
            }
            if (-not $GradeOnly) { Set-CIPPBaselineResult -Result $Skipped -Prior $null -RunId $RunId }
            $Skipped
        }

        # A flat capability list is any-of; a nested array is a group that must also match
        # (AND of any-of groups). Used for the definition and for what a prepare hook returns.
        $Capabilities = $null
        $IsLicensed = {
            param($Required)
            # Built as a List: an if-expression's pipeline output unwraps one array level,
            # which silently turned every capability into its own AND-group.
            $Groups = [System.Collections.Generic.List[object]]::new()
            if (@($Required.Where({ $_ -is [System.Array] })).Count -gt 0) {
                foreach ($Entry in $Required) { $Groups.Add(@($Entry)) }
            } else {
                $Groups.Add(@($Required))
            }
            foreach ($Group in $Groups) {
                if (@(@($Group).Where({ $Capabilities.$_ -eq $true })).Count -eq 0) { return $false }
            }
            $true
        }
        $Required = @($Definition.requiredCapabilities)
        if ($Required.Count -gt 0 -and $Mode -ne 'oneoff') {
            $Capabilities = $(try { Get-CIPPTenantCapabilities -TenantFilter $TenantFilter } catch { $null })
            if (-not (& $IsLicensed $Required)) { return (& $SkipUnlicensed) }
        }

        if (-not $GradeOnly) {
            Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Started `"$Label`" ($Mode) - Run $RunId" -Sev 'Info'
        }

        $ResolvedTable = Get-CippTable -tablename 'BaselineAlignment'
        $SafeTenant = ConvertTo-CIPPODataFilterValue -Value $TenantFilter
        $SafeStandard = ConvertTo-CIPPODataFilterValue -Value $Item.Standard

        # $anyOf: an expected property may declare several acceptable values, e.g.
        # { "$anyOf": ["migrationComplete", null] }. With -UseCurrent a current value inside
        # the set resolves to itself so the compare matches; everywhere the value is
        # displayed or deployed, the first non-null entry is canonical. Membership is HARD:
        # an empty current only matches an explicit null, a boolean only a real boolean.
        $ResolveAnyOf = {
            param($Node, $Current, $UseCurrent)
            if ($Node -is [System.Collections.IDictionary]) { $Node = [PSCustomObject]$Node }
            if ($Node -isnot [System.Management.Automation.PSCustomObject]) {
                # The comma keeps single-element arrays as arrays - a bare return enumerates
                # them, which flattened ['block'] to 'block'.
                if ($Node -is [array]) { return , $Node }
                return $Node
            }
            $Names = @($Node.PSObject.Properties.Name)
            if ($Names.Count -eq 1 -and $Names[0] -eq '$anyOf') {
                $Allowed = @($Node.'$anyOf')
                $IsMember = @($Allowed.Where({
                        if ($null -eq $Current -or ('' -eq "$Current" -and $Current -isnot [bool])) { $null -eq $_ }
                        elseif ($_ -is [bool]) { $Current -is [bool] -and $_ -eq $Current }
                        else { $null -ne $_ -and $_ -eq $Current }
                    })).Count -gt 0
                if ($UseCurrent -and $IsMember) { return $Current }
                return $Allowed.Where({ $null -ne $_ }, 'First')[0]
            }
            $Resolved = [PSCustomObject]@{}
            foreach ($Property in $Node.PSObject.Properties) {
                $Resolved.PSObject.Properties.Add([psnoteproperty]::new($Property.Name, (& $ResolveAnyOf $Property.Value $Current.$($Property.Name) $UseCurrent)))
            }
            $Resolved
        }

        # One row per (tenant, standard). Rows written under the old '<standard>-<templateId>'
        # keys are self-healed: newest by LastRun becomes Prior, siblings are deleted.
        $PriorRows = @(Get-CIPPAzDataTableEntity @ResolvedTable -Filter "PartitionKey eq '$SafeTenant' and StandardName eq '$SafeStandard'")
        $CanonicalRowKey = $Item.Standard -replace '#', '~'
        $StaleRows = @($PriorRows.Where({ $_.RowKey -ne $CanonicalRowKey }))
        if ($StaleRows.Count -gt 0 -and -not $GradeOnly) {
            try { Remove-CIPPAzDataTableEntity -Force @ResolvedTable -Entity $StaleRows } catch { Write-Information "Baselines: stale resolved-row cleanup for $($Item.Standard) on $TenantFilter failed: $($_.Exception.Message)" }
        }
        $Prior = $null
        foreach ($PriorRow in $PriorRows) {
            if ($null -eq $Prior -or [int64]($PriorRow.LastRun ?? 0) -gt [int64]($Prior.LastRun ?? 0)) { $Prior = $PriorRow }
        }
        $PriorStatus = $Prior.Status

        # Per-property verdicts default to 'accept' (tolerate); 'denyDelete' marks the path's
        # object for deletion. Both filter the diff; deny-delete parks the row at Delete
        # Pending instead of scoring it Accepted.
        $AcceptedPaths = $(try { if ($Prior.AcceptedPaths) { $Prior.AcceptedPaths | ConvertFrom-Json -ErrorAction Stop } } catch { $null })
        $AcceptedKeys = @(@($AcceptedPaths.PSObject.Properties.Name).Where({ $_ }))
        $DenyDeleteKeys = @($AcceptedPaths.PSObject.Properties | Where-Object { $_.Name -and $_.Value.verdict -eq 'denyDelete' } | ForEach-Object { $_.Name })
        $ExpectedTemplate = & $Render $Definition.expected $Item.Variables
        $Expected = & $ResolveAnyOf $ExpectedTemplate $null $false
        $Tiers = foreach ($Tier in @($Item.Tiers)) {
            if (-not $Tier) { continue }
            # Normalized the same way as the winning item so the inheritance display shows
            # what the tier actually enforces (defaults applied, tenant tokens resolved),
            # never a raw '%enabled%' template.
            $TierVariables = & $NormalizeVariables $Tier.variables
            [PSCustomObject]@{
                templateName     = $Tier.templateName
                assignedTo       = $Tier.assignedTo
                # For prepare-backed standards the rendered expected is just a template
                # reference, so show what the tier CONFIGURES instead.
                value            = $(if ($Definition.prepare) { $TierVariables } else { & $ResolveAnyOf (& $Render $Definition.expected $TierVariables) $null $false })
                remediateEnabled = [bool]$Tier.remediateEnabled
                alertEnabled     = [bool]$Tier.alertEnabled
                alertOnRemediate = [bool]$Tier.alertOnRemediate
                effective        = [bool]$Tier.effective
            }
        }

        $Result = [PSCustomObject]@{
            Item                = $Item
            Mode                = $Mode
            TriggeredBy         = $TriggeredBy
            ExpectedValue       = $Expected
            CurrentValue        = $null
            Compliant           = $false
            PendingVerification = $false
            LicenseAvailable    = $true
            Status              = $PriorStatus
            Remediated          = $false
            Outcome             = 'Error'
            Diff                = $null
            # Pre-acceptance per-property deviations. The frontend renders these verbatim
            # rather than re-deriving compares, so a custom flow that omits it shows an
            # empty property list on a drifted row.
            RowDiff             = @()
            Manual              = $null
            Inheritance         = @($Tiers)
            AlertEvent          = $null
            # ALL declared read caches, not just the primary: a standard whose executor
            # writes to a secondary cache's object (an outbound connector under an inbound
            # read.cacheType, a dynamic distro under Groups) would otherwise leave that
            # cache stale after remediation, and the stale cache re-detects the fixed
            # drift FOREVER - collect-on-miss never fires on collected-and-empty.
            CacheType           = @(@($Definition.read.requiredCaches) + @($Definition.read.cacheType) | Where-Object { $_ } | Sort-Object -Unique)
        }

        # Two baselines configure this identity at the same level with different settings, so
        # even the expected value is ambiguous: nothing is compared, nothing is written.
        if ($Item.Conflicted -eq $true) {
            if ($GradeOnly) { return $null }
            $Result.ExpectedValue = $null
            $Result.Outcome = 'Conflict'
            $Result.Status = 'Conflict'
            Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Conflict: `"$Label`" is configured with different settings at the same level by $(@($Item.ConflictWith) -join ' and ') - nothing runs until one of them changes. - Run $RunId" -Sev 'Warning'
            if ($PriorStatus -ne 'Conflict' -and $Item.AlertEnabled) { $Result.AlertEvent = 'Conflict' }
            Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
            if ($Result.AlertEvent) { Send-CIPPBaselineAlert -Result $Result }
            return $Result
        }

        # A variable left blank leaves its raw "%var%" token in the spec. That is not a
        # value: comparing it is permanent drift and writing it sends the literal string to
        # the API. Required blanks are always a hard stop; a NON-required blank is one too
        # when its token actually survived into the rendered expected (no default filled it
        # and omitWhenBlank did not prune it). Pruned/optional blanks are legitimate.
        $ConfiguredVariables = $Item.Variables ?? [PSCustomObject]@{}
        $RenderedExpectedJson = $(if ($null -ne $ExpectedTemplate) { ConvertTo-Json -Compress -Depth 100 -InputObject $ExpectedTemplate } else { '' })
        $Unresolved = @(($Definition.variables ?? [PSCustomObject]@{}).PSObject.Properties | ForEach-Object {
                $Configured = $ConfiguredVariables.$($_.Name)
                if ([string]::IsNullOrEmpty("$Configured") -and ($_.Value.required -eq $true -or $RenderedExpectedJson.Contains(('%{0}%' -f $_.Name)))) {
                    $_.Name
                } elseif ($_.Value.type -eq 'switch' -and $Configured -is [string] -and $Configured -ne '') {
                    # Normalize turned every true/false into a bool, so a string here is a custom variable this tenant has no true/false value for.
                    "$($_.Name) ('$Configured' is not true or false for this tenant)"
                } elseif ($_.Value.type -eq 'number' -and $Configured -is [string] -and $Configured -ne '') {
                    "$($_.Name) ('$Configured' is not a number for this tenant)"
                } elseif ($_.Value.type -eq 'number' -and ($Configured -is [long] -or $Configured -is [double]) -and (($null -ne $_.Value.validators.min.value -and $Configured -lt $_.Value.validators.min.value) -or ($null -ne $_.Value.validators.max.value -and $Configured -gt $_.Value.validators.max.value))) {
                    # A tenant's variable never passes the editor's min/max checks.
                    "$($_.Name) ($Configured is outside $($_.Value.validators.min.value ?? 'any')-$($_.Value.validators.max.value ?? 'any') for this tenant)"
                }
            })
        if ($Unresolved.Count -gt 0) {
            if ($GradeOnly) { return $null }
            $Missing = $Unresolved -join ', '
            Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "`"$Label`" is missing a value for $Missing - nothing is compared or changed until the baseline configures it. - Run $RunId" -Sev 'Error'
            $NotConfiguredDetail = "Not configured: no value for $Missing - the standard was skipped instead of comparing or writing the raw variable name."
            $Result.Outcome = 'Error'
            $Result.Status = $PriorStatus ?? 'No Data'
            if ($Prior) {
                # The standard is already visible via its prior row - record the run only.
                $null = Add-CIPPBaselineHistoryEvent -TenantFilter $TenantFilter -Standard $Item.Standard -Mode $Mode -TriggeredBy $TriggeredBy -Outcome 'Error' -Detail $NotConfiguredDetail -RunId $RunId
            } else {
                # First sight: write the No Data row too, or the standard is invisible in the
                # alignment view and reads as if it never made it into the baseline.
                Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId -Detail $NotConfiguredDetail
            }
            return $Result
        }

        # Manual tasks: state lives on the resolved row; the operator completes them.
        if ($Definition.manual) {
            if ($GradeOnly) { return $null }
            $Manual = & $Render $Definition.manual $Item.Variables
            $Result.Manual = $Manual
            $Completed = [bool]($(try { if ($Prior.CurrentValue) { $Prior.CurrentValue | ConvertFrom-Json -ErrorAction Stop } } catch { $null })?.completed)
            $LastDone = if ("$($Prior.LastRemediated)" -match '^\d+$') { [int64]$Prior.LastRemediated } else { 0 }
            $ReopenSeconds = switch ($Manual.reopen) {
                'weekly' { 7 * 86400 }
                'monthly' { 30 * 86400 }
                'quarterly' { 91 * 86400 }
                default { 0 }
            }
            if ($Completed -and $ReopenSeconds -gt 0 -and $LastDone -gt 0 -and $Now -ge ($LastDone + $ReopenSeconds)) {
                $Completed = $false
            }
            $Result.CurrentValue = [PSCustomObject]@{ completed = $Completed }
            $Result.Compliant = $Completed
            if (-not $Completed) {
                $Result.RowDiff = @([PSCustomObject]@{ Property = 'completed'; ExpectedValue = $true; ReceivedValue = $false })
            }
            $Result.Outcome = if ($Completed) { 'Compliant' } else { 'Drift' }
            $Result.Status = if ($Completed) { 'Compliant' } elseif ($PriorStatus -eq 'Accepted') { 'Accepted' } else { 'Drift' }
            if ($Result.Status -eq 'Drift' -and $PriorStatus -ne 'Drift' -and $Item.AlertEnabled) {
                $Result.AlertEvent = 'Drift'
            }
            Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
            if ($Result.AlertEvent) { Send-CIPPBaselineAlert -Result $Result }
            return $Result
        }

        # read.array descends into each cached row's nested array and flattens the elements
        # into the candidate set BEFORE the filters run. filter.property may be a dot-path.
        $ReadCurrent = {
            param([switch]$AllRows)
            $Data = @((New-CIPPDbRequest -TenantFilter $TenantFilter -Type $Definition.read.cacheType).Where({ $_ }))
            if ($Definition.read.array) {
                $Data = @(@(foreach ($Row in $Data) {
                            $Nested = $Row
                            foreach ($Segment in ($Definition.read.array -split '\.')) { $Nested = $Nested.$Segment }
                            $Nested
                        }).Where({ $_ }))
            }
            foreach ($Condition in @($Definition.read.filter)) {
                if (-not $Condition) { continue }
                $Match = & $Render $Condition.value $Item.Variables
                $Property = $Condition.property
                $Data = @($Data.Where({
                        $Candidate = $_
                        foreach ($Segment in ($Property -split '\.')) { $Candidate = $Candidate.$Segment }
                        switch ($Condition.operator) {
                            'ne' { $Candidate -ne $Match }
                            'startsWith' { "$Candidate".StartsWith("$Match") }
                            'notStartsWith' { -not "$Candidate".StartsWith("$Match") }
                            default { $Candidate -eq $Match }
                        }
                    }))
            }
            if ($AllRows) { return , $Data }
            $Value = @($Data)[0]
            if ($Definition.read.object -and $null -ne $Value) {
                foreach ($Segment in ($Definition.read.object -split '\.')) {
                    $Value = $Value.$Segment
                }
            }
            $Value
        }

        # read.rows: a sweep prepare hook without the hook. Grades every cached row against read.rows.match
        # as strings (cached Int64 3 = "3", True = true); an error row or a missing field is unreadable.
        $ReadRows = {
            $Key = "$($Definition.read.rows.key ?? 'id')"
            $Match = & $Render $Definition.read.rows.match $Item.Variables
            $Names = [System.Collections.Generic.List[string]]::new()
            $Wanted = [System.Collections.Generic.List[string]]::new()
            foreach ($Property in ($Match ?? [PSCustomObject]@{}).PSObject.Properties) {
                $Names.Add($Property.Name)
                $Wanted.Add("$($Property.Value)")
            }
            if ($Names.Count -eq 0) { return @{ Current = $null; NoDataReason = 'no settings are configured'; ConfigError = $true } }

            $Rows = & $ReadCurrent -AllRows
            $Offending = [System.Collections.Generic.List[string]]::new()
            $Unreadable = [System.Collections.Generic.List[string]]::new()
            $Total = 0
            foreach ($Row in $Rows) {
                $Id = $Row.$Key
                if (-not $Id) { continue }
                $Total++
                if ($Row.error) { $Unreadable.Add("$Id"); continue }
                $State = 0
                for ($i = 0; $i -lt $Names.Count; $i++) {
                    $Have = $Row.($Names[$i])
                    if ($null -eq $Have) { $State = 2; break }
                    if ("$Have" -ne $Wanted[$i]) { $State = 1 }
                }
                if ($State -eq 2) { $Unreadable.Add("$Id") } elseif ($State -eq 1) { $Offending.Add("$Id") }
            }
            if ($Total -eq 0) { return @{ Current = $null } }
            if ($Unreadable.Count -eq $Total) {
                return @{ Current = $null; NoDataReason = "no row of the $($Definition.read.cacheType) cache could be read ($Total of $Total failed)" }
            }
            $Targets = @(foreach ($Id in $Offending) { [PSCustomObject]@{ id = $Id } })
            $Offending.Sort([System.StringComparer]::CurrentCultureIgnoreCase)
            $Unreadable.Sort([System.StringComparer]::CurrentCultureIgnoreCase)
            @{
                Current = [PSCustomObject]@{
                    offenders  = $Offending.ToArray()
                    unreadable = $Unreadable.ToArray()
                    targets    = $Targets
                }
            }
        }

        # Cache pre-check for TEMPLATE standards only, keyed on read.requiredCaches which only
        # they declare: their verdicts drive policy deploys and their domains change under
        # external hands, so the cache must be complete, recent and live-consistent, collected
        # single-flight. Everything else tolerates normal CIPPDb cadence staleness.
        # The Where-Object is load-bearing: @($null).Count is 1, so an unfiltered @() test is
        # true for every definition that simply omits the property.
        $JustRefreshed = $false
        # Carried into the No Data row so the operator sees WHY there was nothing to grade
        # instead of a bare absence: a thrown collector, a prepare-declared reason, or the
        # generic empty-cache pointer.
        $CollectorFailure = $null
        $PrepareNoDataReason = $null
        $CacheCollector = if ($Definition.read.cacheType) { Get-CIPPBaselineCommand -Name "Set-CIPPDBCache$($Definition.read.cacheType)" }
        $CollectorArgs = @{ TenantFilter = $TenantFilter }
        foreach ($Argument in ($Definition.read.collectorArgs ?? [PSCustomObject]@{}).PSObject.Properties) {
            $CollectorArgs[$Argument.Name] = $Argument.Value
        }
        if ($CacheCollector -and @(@($Definition.read.requiredCaches).Where({ $_ })).Count -gt 0) {
            $JustRefreshed = Wait-CIPPBaselineCacheReady -TenantFilter $TenantFilter -Definition $Definition -RunId $RunId
        }

        # A cache older than a pending remediation still holds the pre-write state and would report the
        # fixed drift again. Bounded to a day so a cache that never refreshes cannot hide drift forever.
        $FreshnessType = $Definition.read.freshnessType ?? $Definition.read.cacheType
        if ($Prior.PendingVerification -eq $true -and -not $Force -and -not $GradeOnly -and -not $JustRefreshed -and $FreshnessType -and
            "$($Prior.LastRemediated)" -match '^\d+$' -and [int64]$Prior.LastRemediated -gt ($Now - 86400)) {
            $CacheMeta = @($(try { Get-CIPPDbItem -TenantFilter $TenantFilter -Type $FreshnessType -CountsOnly } catch { $null }))[0]
            if ($CacheMeta.Timestamp -and ([datetimeoffset]$CacheMeta.Timestamp).ToUnixTimeSeconds() -lt [int64]$Prior.LastRemediated) {
                Write-Information "Baselines: $($Item.Standard) on $TenantFilter is awaiting verification - the $FreshnessType cache predates the remediation."
                $Result.PendingVerification = $true
                $Result.Outcome = 'Skipped-NoCache'
                $Result.Status = $PriorStatus
                return $Result
            }
        }

        if ($Definition.prepare -or $Definition.read.rows) {
            $Prepare = if ($Definition.read.rows) { $ReadRows } else { $Definition.prepare }
            if (-not $Definition.read.rows -and ($Definition.prepare -notmatch '^Get-CIPPBaseline[A-Za-z0-9]+$' -or -not (Get-CIPPBaselineCommand -Name $Definition.prepare))) {
                throw "Prepare function $($Definition.prepare) is not available."
            }
            $Prepared = & $Prepare -Item $Item -TenantFilter $TenantFilter
            # Capabilities only the selected item needs (any-of), e.g. a CA template with risk conditions needs P2.
            if ($Prepared.RequiredCapabilities -and $Mode -ne 'oneoff') {
                $Capabilities ??= $(try { Get-CIPPTenantCapabilities -TenantFilter $TenantFilter } catch { $null })
                if (-not (& $IsLicensed @($Prepared.RequiredCapabilities))) { return (& $SkipUnlicensed) }
            }
            # ConfigError: the hook cannot grade because of the baseline's own settings, so fresh data
            # would not help and re-collecting (a full per-object read for some caches) is skipped.
            if ($null -eq $Prepared.Current -and $CacheCollector -and -not $JustRefreshed -and -not $Prepared.ConfigError) {
                try {
                    $null = & $CacheCollector @CollectorArgs
                    $Prepared = & $Prepare -Item $Item -TenantFilter $TenantFilter
                } catch {
                    $CollectorFailure = $_.Exception.Message
                    Write-Information "Baselines: cache collection for $($Definition.read.cacheType) on $TenantFilter failed: $($_.Exception.Message)"
                }
            }
            $PrepareNoDataReason = if ($Prepared.NoDataReason) { "$($Prepared.NoDataReason)" } elseif ($Prepared.ConfigError) { "this standard's settings in the baseline are incomplete or invalid - edit the baseline and fill in its settings" }
            if ($null -ne $Prepared.Expected) {
                $ExpectedTemplate = $Prepared.Expected
                $Expected = $Prepared.Expected
                $Result.ExpectedValue = $Expected
            }
            # Poisoned-empty cache: the WHOLE policy family came back empty but this policy was
            # live within 7 days, so a flaky collection is likelier than a mass deletion.
            # Report No Data and retry rather than fanning out false drift and deploys.
            if ($Prepared.EmptyFamily) {
                $PriorCurrentParsed = $(try { $Prior.CurrentValue | ConvertFrom-Json -ErrorAction Stop } catch { $null })
                $PriorHadLiveData = if ($PriorCurrentParsed -is [System.Management.Automation.PSCustomObject]) {
                    (-not $PriorCurrentParsed.PSObject.Properties['policyStatus']) -and
                    @(@($PriorCurrentParsed.PSObject.Properties).Where({ $null -ne $_.Value })).Count -gt 0
                } else { $null -ne $PriorCurrentParsed }
                $PriorSawPolicy = $PriorHadLiveData -and
                ([int64]($Prior.LastRun ?? 0) -gt ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 604800))
                if ($PriorSawPolicy) {
                    Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "$($Item.Standard): the $($Definition.read.cacheType) family cache is empty but this policy was live recently - treating as No Data (suspected collection failure), retrying next run." -Sev 'Warning'
                    $Result.Outcome = 'Skipped-NoCache'
                    $Result.Status = $PriorStatus ?? 'No Data'
                    return $Result
                }
            }
            $Current = $Prepared.Current
        } else {
            $Current = & $ReadCurrent
            if ($null -eq $Current -and $CacheCollector -and -not $JustRefreshed) {
                try {
                    $null = & $CacheCollector @CollectorArgs
                    $Current = & $ReadCurrent
                } catch {
                    $CollectorFailure = $_.Exception.Message
                    Write-Information "Baselines: cache collection for $($Definition.read.cacheType) on $TenantFilter failed: $($_.Exception.Message)"
                }
            }
        }

        # A prepare hook that names why it cannot grade leaves nothing to compare or act on. The tenant is
        # licensed by now, so that is an error, and the executor must not run against no data.
        if ($null -eq $Current -and $PrepareNoDataReason) {
            if (-not $GradeOnly -or -not $Prepared.ConfigError) { Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "$($Item.Standard): $PrepareNoDataReason - Run $RunId" -Sev 'Error' }
            $Result.Outcome = 'Error'
            $Result.Status = if ("$PriorStatus".StartsWith('Denied')) { $PriorStatus } else { 'Error' }
            if (-not $GradeOnly) { Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId -Detail "Error: $PrepareNoDataReason" }
            return $Result
        }

        $CheckBeforeRun = $Definition.checkBeforeRun -ne $false

        $ReadDefaults = $Definition.read.defaults
        $Differences = @()
        $PreFilterDifferences = @()
        $ProjectNode = $null
        $ProjectNode = {
            param($ExpectedNode, $CurrentNode)
            $Node = [PSCustomObject]@{}
            foreach ($Property in $ExpectedNode.PSObject.Properties) {
                $Value = if ($null -ne $CurrentNode) { $CurrentNode.$($Property.Name) } else { $null }
                # $anyOf sets are leaf declarations, not shapes to descend into.
                if ($Property.Value -is [System.Management.Automation.PSCustomObject] -and
                    -not $Property.Value.PSObject.Properties['$anyOf'] -and
                    $Value -is [System.Management.Automation.PSCustomObject]) {
                    $Value = & $ProjectNode $Property.Value $Value
                }
                $Node.PSObject.Properties.Add([psnoteproperty]::new($Property.Name, $Value))
            }
            $Node
        }
        if ($null -ne $Current) {
            $Projected = [PSCustomObject]@{}
            foreach ($Property in $Expected.PSObject.Properties.Name) {
                $Value = $Current.$Property
                $ExpectedLeaf = $Expected.$Property
                if (-not $Definition.prepare -and
                    $ExpectedLeaf -is [System.Management.Automation.PSCustomObject] -and
                    -not $ExpectedLeaf.PSObject.Properties['$anyOf'] -and
                    $Value -is [System.Management.Automation.PSCustomObject]) {
                    $Value = & $ProjectNode $ExpectedLeaf $Value
                }
                if ($null -eq $Value -and $null -ne $ReadDefaults -and $ReadDefaults.PSObject.Properties[$Property]) {
                    $Value = $ReadDefaults.$Property
                }
                $Projected.PSObject.Properties.Add([psnoteproperty]::new($Property, $Value))
            }
            $Result.CurrentValue = $Projected
            $CompareExpected = & $ResolveAnyOf $ExpectedTemplate $Current $true
            $CompareTypes = @(@($Prepared.CompareType).Where({ $_ }))
            $Differences = @(Compare-CIPPIntuneObject -ReferenceObject $CompareExpected -DifferenceObject $Projected -CompareType $CompareTypes | Where-Object { $_ })

            $HardCompareEnabled = $Definition.hardCompare -ne $false
            $HardGapExclusions = @(Get-CIPPIntuneCompareExclusions -AppProtection:($CompareTypes -contains 'AppProtection'))
            $AddHardGaps = $null
            $AddHardGaps = {
                param($ExpectedNode, $CurrentNode, $Prefix, $Gaps)
                foreach ($ExpectedProperty in ($ExpectedNode ?? [PSCustomObject]@{}).PSObject.Properties) {
                    if ($HardGapExclusions -contains $ExpectedProperty.Name -or $ExpectedProperty.Name -like '*@OData*' -or $ExpectedProperty.Name -like '#microsoft.graph*') { continue }
                    $Path = if ($Prefix) { '{0}.{1}' -f $Prefix, $ExpectedProperty.Name } else { $ExpectedProperty.Name }
                    $ExpectedLeaf = $ExpectedProperty.Value
                    $CurrentLeaf = if ($null -ne $CurrentNode) { $CurrentNode.$($ExpectedProperty.Name) } else { $null }
                    if ($ExpectedLeaf -is [System.Management.Automation.PSCustomObject]) {
                        & $AddHardGaps $ExpectedLeaf $CurrentLeaf $Path $Gaps
                    } elseif ($ExpectedLeaf -is [bool] -or $ExpectedLeaf -is [int] -or $ExpectedLeaf -is [int64] -or $ExpectedLeaf -is [double] -or $ExpectedLeaf -is [decimal]) {
                        if ($null -eq $CurrentLeaf -or ('' -eq "$CurrentLeaf" -and $CurrentLeaf -isnot [bool])) {
                            $Gaps.Add([PSCustomObject]@{ Property = $Path; ExpectedValue = $ExpectedLeaf; ReceivedValue = $CurrentLeaf })
                        }
                    }
                }
            }
            # StrictCompare: properties a prepare declares as always-compared, exact and
            # type-strict, regardless of compare type.
            foreach ($StrictProperty in @(@($Prepared.StrictCompare).Where({ $_ }))) {
                $ExpectedStrict = $CompareExpected.$StrictProperty
                $CurrentStrict = $Projected.$StrictProperty
                if ("$ExpectedStrict" -ne "$CurrentStrict" -and @(@($Differences).Where({ $_.Property -eq $StrictProperty })).Count -eq 0) {
                    $Differences = @($Differences) + @([PSCustomObject]@{ Property = $StrictProperty; ExpectedValue = $ExpectedStrict; ReceivedValue = $CurrentStrict })
                }
            }

            $HardGaps = [System.Collections.Generic.List[object]]::new()
            if ($HardCompareEnabled -and $CompareTypes -notcontains 'Catalog') {
                & $AddHardGaps $CompareExpected $Projected '' $HardGaps
            }
            if ($HardGaps.Count -gt 0) {
                $Merged = [System.Collections.Generic.List[object]]::new()
                foreach ($Difference in $Differences) { $Merged.Add($Difference) }
                foreach ($Gap in $HardGaps) {
                    if (@(@($Differences).Where({ $_.Property -eq $Gap.Property })).Count -eq 0) { $Merged.Add($Gap) }
                }
                $Differences = @($Merged)
            }

            # An accepted path tolerates that property's drift and only that property's.
            # Prefix matches cover nested paths.
            $PreFilterDifferences = $Differences
            if ($AcceptedKeys.Count -gt 0) {
                $Differences = @(@($Differences).Where({
                        $Property = $_.Property
                        -not ($AcceptedKeys | Where-Object { $Property -eq $_ -or $Property.StartsWith("$_.") })
                    }))
            }
            $Result.Diff = $Differences
            $Result.RowDiff = $PreFilterDifferences
        }
        $Compliant = ($null -ne $Current) -and ($Differences.Count -eq 0)
        $PathAccepted = $PreFilterDifferences.Count -gt $Differences.Count

        # GradeOnly stops here: the verdict is the product, nothing is persisted, nothing
        # is remediated. An empty read grades non-compliant so the caller retries honestly.
        if ($GradeOnly) {
            return [PSCustomObject]@{
                Compliant    = [bool]$Compliant
                CurrentValue = $Result.CurrentValue
                Diff         = @($Differences)
            }
        }

        if ($Mode -ne 'compare' -and $Definition.delete -and $DenyDeleteKeys.Count -gt 0 -and $null -ne $Current) {
            $DeletedKeys = [System.Collections.Generic.List[string]]::new()
            foreach ($DenyKey in $DenyDeleteKeys) {
                $Target = $Current.$DenyKey
                # No target means the object is already gone - the verdict is stale.
                if (-not $Target -or -not "$($Target.id)") {
                    $DeletedKeys.Add($DenyKey)
                    continue
                }
                # The verdict author is the accountable party, captured before the verdict is
                # cleared and stamped on the audit event.
                $VerdictBy = "$($AcceptedPaths.$DenyKey.by)"
                try {
                    $DeleteExecutor = "Invoke-CIPPBaselineDelete$($Definition.delete.executor)"
                    if ($Definition.delete.executor -notmatch '^[A-Za-z0-9]+$' -or -not (Get-CIPPBaselineCommand -Name $DeleteExecutor)) {
                        throw "Unknown delete executor '$($Definition.delete.executor)' on $($Definition.name)."
                    }
                    & $DeleteExecutor -Target $Target -TenantFilter $TenantFilter
                    $DeletedKeys.Add($DenyKey)
                    Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Deleted `"$DenyKey`" for `"$Label`" as ordered by the denied deviation - Run $RunId" -Sev 'Info'
                    # A deletion is irreversible: it gets its own immutable history event
                    # naming the object AND who ordered it, not just Remediated=true.
                    $null = Add-CIPPBaselineHistoryEvent -TenantFilter $TenantFilter -Standard $Item.Standard -Mode 'delete' -TriggeredBy ($VerdictBy ? $VerdictBy : $TriggeredBy) -Outcome 'Deleted' -Detail "Deleted '$DenyKey' (id $($Target.id)) as ordered by the denied deviation" -RunId $RunId -Remediated $true
                } catch {
                    Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Failed to delete `"$DenyKey`" for `"$Label`": $($_.Exception.Message) - Run $RunId" -Sev 'Error'
                    $null = Add-CIPPBaselineHistoryEvent -TenantFilter $TenantFilter -Standard $Item.Standard -Mode 'delete' -TriggeredBy ($VerdictBy ? $VerdictBy : $TriggeredBy) -Outcome 'Delete Failed' -Detail "Failed to delete '$DenyKey': $($_.Exception.Message)" -RunId $RunId
                }
            }
            if ($DeletedKeys.Count -gt 0) {
                foreach ($DeletedKey in $DeletedKeys) { $AcceptedPaths.PSObject.Properties.Remove($DeletedKey) }
                $AcceptedKeys = @(@($AcceptedPaths.PSObject.Properties.Name).Where({ $_ }))
                $DenyDeleteKeys = @($AcceptedPaths.PSObject.Properties | Where-Object { $_.Name -and $_.Value.verdict -eq 'denyDelete' } | ForEach-Object { $_.Name })
                if ($Prior) { $Prior | Add-Member -NotePropertyName 'AcceptedPaths' -NotePropertyValue (ConvertTo-Json -Compress -Depth 20 -InputObject $AcceptedPaths) -Force }
                $DropDeleted = {
                    param($Entries)
                    @(@($Entries).Where({
                            $Property = $_.Property
                            -not ($DeletedKeys | Where-Object { $Property -eq $_ -or $Property.StartsWith("$_.") })
                        }))
                }
                $PreFilterDifferences = & $DropDeleted $PreFilterDifferences
                $Differences = & $DropDeleted $Differences
                $Result.Diff = $Differences
                $Result.RowDiff = $PreFilterDifferences
                $Result.Remediated = $true
                $Compliant = ($Differences.Count -eq 0)
                $PathAccepted = $PreFilterDifferences.Count -gt $Differences.Count
                if ($DenyDeleteKeys.Count -eq 0 -and $PriorStatus -eq 'Denied - Delete Pending') { $PriorStatus = 'Drift' }
            }
        }

        $Expires = if ("$($Prior.DeviationExpires)" -match '^\d+$') { [int64]$Prior.DeviationExpires } else { 0 }
        # A row accepted property by property tolerates only those properties.
        $AcceptActive = $PriorStatus -eq 'Accepted' -and ($Expires -eq 0 -or $Now -lt $Expires) -and -not ($AcceptedKeys.Count -gt 0 -and $Differences.Count -gt 0)
        $RemediateOnExpire = $PriorStatus -eq 'Accepted' -and $Expires -gt 0 -and $Now -ge $Expires -and [bool]$Prior.RemediateOnExpire
        # A denied deviation is an operator order: remediate regardless of configured posture.
        $DeniedRemediate = $PriorStatus -eq 'Denied - Remediate Pending'

        if ($Mode -eq 'oneoff' -and -not $Compliant -and $null -ne $Current -and ($AcceptActive -or $PathAccepted -or $PriorStatus -eq 'Denied - Delete Pending')) {
            Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "`"$Label`" not remediated: it has accepted or denied deviations. Undo or deny them first. - Run $RunId" -Sev 'Warning'
        }

        if (-not $Compliant -and $null -ne $Current -and $AcceptActive) {
            $Result.Outcome = 'Drift'
            $Result.Status = 'Accepted'
            Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
            return $Result
        }
        if (-not $Compliant -and $null -ne $Current -and $PriorStatus -eq 'Denied - Delete Pending') {
            # Either a ROW-level deny (which never bulk-deletes - deletion is a per-object
            # decision) or a per-path verdict whose delete failed. Both retry next run.
            $Result.Outcome = 'Drift'
            $Result.Status = 'Denied - Delete Pending'
            Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
            return $Result
        }
        if ($Compliant -and $PathAccepted -and $PriorStatus -ne 'Denied - Remediate Pending') {
            # Aligned only because every deviating property is individually triaged.
            $DenyDeleteLive = $DenyDeleteKeys.Count -gt 0 -and @(@($PreFilterDifferences).Where({
                    $Property = $_.Property
                    $DenyDeleteKeys | Where-Object { $Property -eq $_ -or $Property.StartsWith("$_.") }
                })).Count -gt 0
            $Result.Diff = $PreFilterDifferences
            $Result.Outcome = 'Drift'
            $Result.Status = $(if ($DenyDeleteLive) { 'Denied - Delete Pending' } else { 'Accepted' })
            Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
            return $Result
        }

        # Any live triage blocks remediation, including the fail-open path: remediation writes
        # the WHOLE expected object and would wipe an accepted property's deviation with it.
        $PathHold = $AcceptedKeys.Count -gt 0 -and ($PathAccepted -or $null -eq $Current)
        $TriageHold = $AcceptActive -or $PriorStatus -eq 'Denied - Delete Pending' -or $PathHold
        $RemediationAllowed = (($Mode -eq 'oneoff') -or ($Mode -eq 'run' -and ($Item.RemediateEnabled -or $RemediateOnExpire -or $DeniedRemediate))) -and -not $TriageHold
        $WriteNeeded = (-not $Compliant) -or $Force.IsPresent -or (-not $CheckBeforeRun)

        # Detect standards carry no remediate executor by design - report-only tripwires.
        if ($Mode -ne 'compare' -and $RemediationAllowed -and $WriteNeeded -and $Definition.remediate) {
            $ExpectedJson = ConvertTo-Json -Compress -Depth 100 -InputObject $Expected
            try {
                $Rendered = & $Render $Definition.remediate $Item.Variables
                # Resolved by convention, never a switch: a new executor is one new file.
                # Every executor takes the same three arguments; -Current is the read result
                # (declarative or prepared), which sweeps and object-scoped writes need and
                # everything else ignores.
                $ExecutorName = "Invoke-CIPPBaseline$($Definition.remediate.executor)"
                if ($Definition.remediate.executor -notmatch '^[A-Za-z0-9]+$' -or -not (Get-CIPPBaselineCommand -Name $ExecutorName)) {
                    throw "Unknown remediate executor '$($Definition.remediate.executor)' on $($Definition.name)."
                }
                $ExecutorOutput = & $ExecutorName -Remediate $Rendered -TenantFilter $TenantFilter -Current $Current
            } catch {
                    if ($Compliant) {
                    Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "`"$Label`" is already compliant; the forced rewrite was rejected and ignored: $($_.Exception.Message) - Run $RunId" -Sev 'Info'
                    $Result.Compliant = $true
                    $Result.Outcome = 'Compliant'
                    $Result.Status = 'Compliant'
                    Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
                    return $Result
                }
                Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Failed to change `"$Label`" to $ExpectedJson`: $($_.Exception.Message) - Run $RunId" -Sev 'Error' -LogData (Get-CippException -Exception $_)
                $Result.Outcome = 'Error'
                # A failed write is not tenant drift: the row must not show Drift with an
                # empty diff. A pending deny is an operator order and survives the failure.
                $Result.Status = if ("$PriorStatus".StartsWith('Denied')) { $PriorStatus } else { 'Error' }
                Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
                return $Result
            }
            # A self-gating executor (checkBeforeRun:false, fingerprint-compared) returns
            # Changed=$false when it wrote nothing; that run is Compliant, not Remediated.
            $ExecutorSkipped = $null -ne $ExecutorOutput -and $ExecutorOutput.PSObject.Properties['Changed'] -and $ExecutorOutput.Changed -eq $false
            if ($ExecutorSkipped) {
                $Result.Compliant = $true
                $Result.Outcome = 'Compliant'
                $Result.Status = 'Compliant'
            } else {
                $ChangedFrom = if (-not $Compliant -and $null -ne $Result.CurrentValue) { " from $(ConvertTo-Json -Compress -Depth 100 -InputObject $Result.CurrentValue)" }
                Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Successfully changed `"$Label`"$ChangedFrom to $ExpectedJson - Run $RunId" -Sev 'Info'
                # Optimistic post-write: the next run's cache read verifies it.
                $Result.CurrentValue = $Expected
                $Result.Compliant = $true
                $Result.RowDiff = @()
                $Result.PendingVerification = $true
                $Result.Remediated = $true
                $Result.Outcome = 'Remediated'
                $Result.Status = 'Compliant'
                # Edge-triggered like the Drift alert: checkBeforeRun:false standards write every
                # run, so alerting on a steady-state rewrite would fire forever with nothing changed.
                # An operator-triggered fix is not news to the operator, and the alert says "automatically".
                if ($Item.AlertOnRemediate -and $PriorStatus -ne 'Compliant' -and $TriggeredBy -eq 'schedule') { $Result.AlertEvent = 'Remediated' }
            }
        } elseif ($Compliant) {
            $Result.Compliant = $true
            $Result.Outcome = 'Compliant'
            $Result.Status = 'Compliant'
        } elseif ($null -eq $Current) {
            # No live object to grade. First sight writes a visible 'No Data' row carrying the
            # reason: an invisible standard is indistinguishable from one the migration or the
            # editor dropped, which is exactly how a fleet of collector failures reads to an
            # operator. A prior row stays untouched so a transient collection failure never
            # overwrites known-good state with No Data.
            $NoDataReason = if ($PrepareNoDataReason) {
                $PrepareNoDataReason
            } elseif ($CollectorFailure) {
                "collecting the $($Definition.read.cacheType) cache failed: $CollectorFailure"
            } elseif (-not $CacheCollector) {
                "no collector exists for the $($Definition.read.cacheType) cache"
            } else {
                "the $($Definition.read.cacheType) cache has no data for this tenant after collection - check the CIPPDBCache log entries for this tenant for the collection error"
            }
            Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "$($Item.Standard): $NoDataReason - reported as No Data, remediation does not apply. - Run $RunId" -Sev 'Info'
            $Result.Outcome = 'Skipped-NoCache'
            $Result.Status = $PriorStatus ?? 'No Data'
            if (-not $Prior -and -not $GradeOnly) {
                Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId -Detail "No Data: $NoDataReason"
            }
            return $Result
        } else {
            $Result.Outcome = 'Drift'
            # A pending deny is an operator order: a run that could not remediate must not
            # silently clear it. Alerts fire on the transition INTO drift, not every run.
            $Result.Status = if ("$PriorStatus".StartsWith('Denied')) { $PriorStatus } elseif ($PathAccepted) { 'Partially Accepted' } else { 'Drift' }
            if ($Result.Status -in @('Drift', 'Partially Accepted') -and $PriorStatus -notin @('Drift', 'Partially Accepted') -and $Item.AlertEnabled) { $Result.AlertEvent = 'Drift' }
        }

        Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId
        if ($Result.AlertEvent) { Send-CIPPBaselineAlert -Result $Result }
        return $Result
    } catch {
        Write-LogMessage -API 'Baselines' -tenant $TenantFilter -message "Baseline run failed for $($Item.Standard) on ${TenantFilter}: $($_.Exception.Message)" -Sev 'Error'
        if ($GradeOnly) { return $null }
        if ($Result) {
            $Result.Outcome = 'Error'
            # An error is not a verification: a pending row stays pending.
            $Result.PendingVerification = [bool]$Prior.PendingVerification
            try { Set-CIPPBaselineResult -Result $Result -Prior $Prior -RunId $RunId } catch { Write-Information "Set-CIPPBaselineResult failed: $($_.Exception.Message)" }
            return $Result
        }
    }
}
