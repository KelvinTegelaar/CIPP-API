function Compare-CIPPIntuneObject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$ReferenceObject,

        [Parameter(Mandatory = $true)]
        [PSCustomObject]$DifferenceObject,

        [Parameter(Mandatory = $false)]
        [string[]]$ExcludeProperties = @(),
        [Parameter(Mandatory = $false)]
        [string[]]$CompareType = @()
    )

    # Reusable settings carry a per-entry instance id that Intune mints on create, held in the
    # child whose settingDefinitionId ends in '_id'. A template keeps the ids from the tenant it
    # was captured in, so every entry differs on first read and the setting reports drift forever
    # even when it deployed correctly. The exclusion list cannot express this: it matches property
    # names, and this is a value keyed by a sibling settingDefinitionId.
    if ($CompareType -contains 'ReusablePolicySetting') {
        function Clear-ReusableInstanceId {
            param($Node)
            if ($null -eq $Node) { return }
            if ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string]) {
                foreach ($Item in $Node) { Clear-ReusableInstanceId -Node $Item }
                return
            }
            if ($Node -isnot [psobject]) { return }

            foreach ($Child in @($Node.children)) {
                if ($Child.settingDefinitionId -like '*_id' -and $Child.simpleSettingValue) {
                    $Child.simpleSettingValue.value = ''
                }
            }
            foreach ($Prop in $Node.PSObject.Properties) {
                if ($Prop.Name -eq 'children') { continue }
                Clear-ReusableInstanceId -Node $Prop.Value
            }
        }
        # Copy first: these objects belong to the caller, and the standard reuses the template body
        # to build the remediation payload, where the real ids still matter.
        $ReferenceObject = $ReferenceObject | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json
        $DifferenceObject = $DifferenceObject | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json
        Clear-ReusableInstanceId -Node $ReferenceObject
        Clear-ReusableInstanceId -Node $DifferenceObject
    }

    if ($CompareType -notcontains 'Catalog') {
        # The exclusion list lives in Get-CIPPIntuneCompareExclusions - the baseline
        # engine's hard-gap pass consumes the SAME list so it never resurrects a
        # property this compare deliberately ignores.
        $defaultExcludeProperties = @(Get-CIPPIntuneCompareExclusions -AppProtection:($CompareType -contains 'AppProtection'))

        $excludeProps = $defaultExcludeProperties + $ExcludeProperties
        $result = [System.Collections.Generic.List[PSObject]]::new()

        function ShouldSkipProperty {
            param (
                [string]$PropertyName
            )
            return ($PropertyName -like '*@OData*' -or
                $PropertyName -like '#microsoft.graph*' -or
                $excludeProps -contains $PropertyName)
        }

        function ShouldCompareAsUnorderedSet {
            param (
                [string]$PropertyPath
            )
            # Properties that should be compared as sets (order doesn't matter)
            $unorderedSetPatterns = @(
                'includeGroups',
                'excludeGroups',
                'includeUsers',
                'excludeUsers',
                'includeApplications',
                'excludeApplications',
                'includeRoles',
                'excludeRoles',
                'includePlatforms',
                'excludePlatforms',
                'includeLocations',
                'excludeLocations',
                'includeDevices',
                'excludeDevices',
                'includeGuestOrExternalUserTypes',
                'excludeGuestOrExternalUserTypes',
                'NotifyUser'
            )

            foreach ($pattern in $unorderedSetPatterns) {
                if ($PropertyPath -match "\.$pattern(\.\d+)?$" -or $PropertyPath -eq $pattern) {
                    return $true
                }
            }
            return $false
        }

        function Compare-ObjectsRecursively {
            param (
                [Parameter(Mandatory = $true)]
                $Object1,

                [Parameter(Mandatory = $true)]
                $Object2,

                [Parameter(Mandatory = $false)]
                [string]$PropertyPath = '',
                [int]$Depth = 0,
                [int]$MaxDepth = 20
            )

            if ($Depth -ge $MaxDepth) {
                $result.Add([PSCustomObject]@{
                        Property      = $PropertyPath
                        ExpectedValue = '[MaxDepthExceeded]'
                        ReceivedValue = '[MaxDepthExceeded]'
                    })
                return
            }

            if (($null -eq $Object1 -or $Object1 -eq '') -and ($null -eq $Object2 -or $Object2 -eq '')) {
                return
            }

            if (($null -eq $Object1 -or $Object1 -eq '') -xor ($null -eq $Object2 -or $Object2 -eq '')) {
                $result.Add([PSCustomObject]@{
                        Property      = $PropertyPath
                        ExpectedValue = if ($null -eq $Object1) { '' } else { $Object1 }
                        ReceivedValue = if ($null -eq $Object2) { '' } else { $Object2 }
                    })
                return
            }

            # A JSON round-trip collapses a single-element collection to its scalar and widens
            # int to long: wrapper and width differences are not value differences, and the
            # type gate below would report them with identical-looking values on both sides.
            # A multi-element collection against a scalar stays a real difference.
            $Object1IsList = $Object1 -isnot [string] -and ($Object1 -is [Array] -or $Object1 -is [System.Collections.IList])
            $Object2IsList = $Object2 -isnot [string] -and ($Object2 -is [Array] -or $Object2 -is [System.Collections.IList])
            if ($Object1IsList -xor $Object2IsList) {
                $ListSide = if ($Object1IsList) { $Object1 } else { $Object2 }
                if (@($ListSide).Count -eq 1) {
                    Compare-ObjectsRecursively -Object1 @($Object1)[0] -Object2 @($Object2)[0] -PropertyPath $PropertyPath -Depth ($Depth + 1) -MaxDepth $MaxDepth
                } else {
                    $result.Add([PSCustomObject]@{
                            Property      = $PropertyPath
                            ExpectedValue = (@($Object1) -join ', ')
                            ReceivedValue = (@($Object2) -join ', ')
                        })
                }
                return
            }
            $NumericTypes = @([int], [long], [double], [decimal], [int16], [byte], [single])
            $Object1IsNumber = @($NumericTypes | Where-Object { $Object1 -is $_ }).Count -gt 0
            $Object2IsNumber = @($NumericTypes | Where-Object { $Object2 -is $_ }).Count -gt 0
            if ($Object1IsNumber -and $Object2IsNumber) {
                if ($Object1 -ne $Object2) {
                    $result.Add([PSCustomObject]@{
                            Property      = $PropertyPath
                            ExpectedValue = $Object1
                            ReceivedValue = $Object2
                        })
                }
                return
            }

            if (-not ($Object1IsList -and $Object2IsList) -and $Object1.GetType() -ne $Object2.GetType()) {
                $result.Add([PSCustomObject]@{
                        Property      = $PropertyPath
                        ExpectedValue = $Object1
                        ReceivedValue = $Object2
                    })
                return
            }

            # Short-circuit recursion for primitive types
            $primitiveTypes = @([string], [int], [long], [bool], [double], [decimal], [datetime], [timespan], [guid] )
            foreach ($type in $primitiveTypes) {
                if ($Object1 -is $type -and $Object2 -is $type) {
                    if ($Object1 -ne $Object2) {
                        $result.Add([PSCustomObject]@{
                                Property      = $PropertyPath
                                ExpectedValue = $Object1
                                ReceivedValue = $Object2
                            })
                    }
                    return
                }
            }

            if ($Object1 -is [System.Collections.IDictionary]) {
                $allKeys = @($Object1.Keys) + @($Object2.Keys) | Select-Object -Unique

                foreach ($key in $allKeys) {
                    if (ShouldSkipProperty -PropertyName $key) { continue }

                    $newPath = if ($PropertyPath) { "$PropertyPath.$key" } else { $key }

                    if ($Object1.ContainsKey($key) -and $Object2.ContainsKey($key)) {
                        if ($Object1[$key] -and $Object2[$key]) {
                            Compare-ObjectsRecursively -Object1 $Object1[$key] -Object2 $Object2[$key] -PropertyPath $newPath -Depth ($Depth + 1) -MaxDepth $MaxDepth
                        }
                    } elseif ($Object1.ContainsKey($key)) {
                        $result.Add([PSCustomObject]@{
                                Property      = $newPath
                                ExpectedValue = $Object1[$key]
                                ReceivedValue = ''
                            })
                    } else {
                        $result.Add([PSCustomObject]@{
                                Property      = $newPath
                                ExpectedValue = ''
                                ReceivedValue = $Object2[$key]
                            })
                    }
                }
            } elseif ($Object1 -is [Array] -or $Object1 -is [System.Collections.IList]) {
                # Check if this array should be compared as an unordered set
                if (ShouldCompareAsUnorderedSet -PropertyPath $PropertyPath) {
                    # For unordered sets, compare contents regardless of order
                    if ($Object1.Count -ne $Object2.Count) {
                        # Different lengths - report the actual values so a technician
                        # can see exactly what differs and decide on the action.
                        $result.Add([PSCustomObject]@{
                                Property      = $PropertyPath
                                ExpectedValue = ($Object1 -join ', ')
                                ReceivedValue = ($Object2 -join ', ')
                            })
                    } else {
                        # Same length - check if all items exist in both arrays
                        $array1Sorted = @($Object1 | Sort-Object)
                        $array2Sorted = @($Object2 | Sort-Object)

                        for ($i = 0; $i -lt $array1Sorted.Count; $i++) {
                            $item1 = $array1Sorted[$i]
                            $item2 = $array2Sorted[$i]

                            # For primitive types, direct comparison
                            if ($item1 -is [string] -or $item1 -is [int] -or $item1 -is [long] -or $item1 -is [bool] -or $item1 -is [double] -or $item1 -is [decimal]) {
                                if ($item1 -ne $item2) {
                                    # Items don't match even after sorting - arrays have different contents
                                    $result.Add([PSCustomObject]@{
                                            Property      = $PropertyPath
                                            ExpectedValue = ($Object1 -join ', ')
                                            ReceivedValue = ($Object2 -join ', ')
                                        })
                                    break
                                }
                            } else {
                                # For complex objects, recursively compare with a generic path
                                $newPath = "$PropertyPath[$i]"
                                Compare-ObjectsRecursively -Object1 $item1 -Object2 $item2 -PropertyPath $newPath -Depth ($Depth + 1) -MaxDepth $MaxDepth
                            }
                        }
                    }
                } else {
                    # Ordered array comparison (original behavior)
                    $maxLength = [Math]::Max($Object1.Count, $Object2.Count)

                    for ($i = 0; $i -lt $maxLength; $i++) {
                        $newPath = "$PropertyPath.$i"

                        if ($i -lt $Object1.Count -and $i -lt $Object2.Count) {
                            Compare-ObjectsRecursively -Object1 $Object1[$i] -Object2 $Object2[$i] -PropertyPath $newPath -Depth ($Depth + 1) -MaxDepth $MaxDepth
                        } elseif ($i -lt $Object1.Count) {
                            $result.Add([PSCustomObject]@{
                                    Property      = $newPath
                                    ExpectedValue = $Object1[$i]
                                    ReceivedValue = ''
                                })
                        } else {
                            $result.Add([PSCustomObject]@{
                                    Property      = $newPath
                                    ExpectedValue = ''
                                    ReceivedValue = $Object2[$i]
                                })
                        }
                    }
                }
            } elseif ($Object1 -is [PSCustomObject] -or $Object1.PSObject.Properties.Count -gt 0) {
                # Skip comparison if either object is an array - arrays can't have custom properties set
                $isObj1Array = $Object1 -is [Array] -or $Object1 -is [System.Collections.IList]
                $isObj2Array = $Object2 -is [Array] -or $Object2 -is [System.Collections.IList]
                if ($isObj1Array -or $isObj2Array) {
                    return
                }

                # Safely get property names - ensure objects are not arrays before accessing PSObject.Properties
                $allPropertyNames = @()
                try {
                    if (-not ($Object1 -is [Array] -or $Object1 -is [System.Collections.IList])) {
                        $allPropertyNames += $Object1.PSObject.Properties | Select-Object -ExpandProperty Name
                    }
                    if (-not ($Object2 -is [Array] -or $Object2 -is [System.Collections.IList])) {
                        $allPropertyNames += $Object2.PSObject.Properties | Select-Object -ExpandProperty Name
                    }
                    $allPropertyNames = $allPropertyNames | Select-Object -Unique
                } catch {
                    return
                }

                foreach ($propName in $allPropertyNames) {
                    if (ShouldSkipProperty -PropertyName $propName) { continue }

                    $newPath = if ($PropertyPath) { "$PropertyPath.$propName" } else { $propName }
                    # Safely check if properties exist - ensure objects are not arrays
                    $prop1Exists = $false
                    $prop2Exists = $false
                    try {
                        if (-not ($Object1 -is [Array] -or $Object1 -is [System.Collections.IList])) {
                            $prop1Exists = $Object1.PSObject.Properties.Name -contains $propName
                        }
                        if (-not ($Object2 -is [Array] -or $Object2 -is [System.Collections.IList])) {
                            $prop2Exists = $Object2.PSObject.Properties.Name -contains $propName
                        }
                    } catch {
                        continue
                    }

                    if ($prop1Exists -and $prop2Exists) {
                        try {
                            # Double-check arrays before accessing properties
                            if (($Object1 -is [Array] -or $Object1 -is [System.Collections.IList]) -or
                                ($Object2 -is [Array] -or $Object2 -is [System.Collections.IList])) {
                                continue
                            }
                            $val1 = $Object1.$propName
                            $val2 = $Object2.$propName
                            $val1IsEmpty = ($null -eq $val1 -or $val1 -eq '' -or ($val1 -is [Array] -and $val1.Count -eq 0))
                            $val2IsEmpty = ($null -eq $val2 -or $val2 -eq '' -or ($val2 -is [Array] -and $val2.Count -eq 0))
                            if ($val1IsEmpty -and $val2IsEmpty) {
                                # Both empty (null, "", []) - no difference
                                continue
                            }
                            if ($null -ne $val1 -and $null -ne $val2) {
                                Compare-ObjectsRecursively -Object1 $val1 -Object2 $val2 -PropertyPath $newPath -Depth ($Depth + 1) -MaxDepth $MaxDepth
                            } elseif (-not $val1IsEmpty -or -not $val2IsEmpty) {
                                # One side is null/empty, the other is not - report as difference
                                $result.Add([PSCustomObject]@{
                                        Property      = $newPath
                                        ExpectedValue = if ($null -eq $val1) { '' } else { $val1 }
                                        ReceivedValue = if ($null -eq $val2) { '' } else { $val2 }
                                    })
                            }
                        } catch {
                            throw
                        }
                    } elseif ($prop1Exists) {
                        try {
                            $val = $Object1.$propName
                            $valIsEmpty = ($null -eq $val -or $val -eq '' -or ($val -is [Array] -and $val.Count -eq 0))
                            if (-not $valIsEmpty) {
                                $result.Add([PSCustomObject]@{
                                        Property      = $newPath
                                        ExpectedValue = $val
                                        ReceivedValue = ''
                                    })
                            }
                        } catch {
                            throw
                        }
                    } else {
                        try {
                            $val = $Object2.$propName
                            $valIsEmpty = ($null -eq $val -or $val -eq '' -or ($val -is [Array] -and $val.Count -eq 0))
                            if (-not $valIsEmpty) {
                                $result.Add([PSCustomObject]@{
                                        Property      = $newPath
                                        ExpectedValue = ''
                                        ReceivedValue = $val
                                    })
                            }
                        } catch {
                            throw
                        }
                    }
                }
            } else {
                $val1 = $Object1.ToString()
                $val2 = $Object2.ToString()

                if ($val1 -ne $val2) {
                    $result.Add([PSCustomObject]@{
                            Property      = $PropertyPath
                            ExpectedValue = $val1
                            ReceivedValue = $val2
                        })
                }
            }
        }

        $obj1 = if ($ReferenceObject -is [string]) {
            $ReferenceObject | ConvertFrom-Json -AsHashtable -Depth 100
        } else {
            $ReferenceObject
        }

        $obj2 = if ($DifferenceObject -is [string]) {
            $DifferenceObject | ConvertFrom-Json -AsHashtable -Depth 100
        } else {
            $DifferenceObject
        }

        # CompareType 'ca': a CA template stores grantControls.authenticationStrength as a bare
        # { id } reference - which is also all New-CIPPCAPolicy ever writes - while Graph returns
        # the strength fully expanded on read. Comparing those two shapes reported displayName,
        # description, policyType, requirementsSatisfied and allowedCombinations as drift on every
        # run, which remediation could never clear because none of them are writable through the CA
        # policy. Collapse both sides to the display name, the identity deployment matches on.
        if ($CompareType -contains 'ca' -and $obj1 -and $obj2) {
            # Clone first - the callers keep using their objects after the compare.
            $obj1 = $obj1 | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json -Depth 100
            $obj2 = $obj2 | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json -Depth 100
            # Graph always expands on read, so the live side names the template's bare id for us.
            $StrengthNames = @{}
            foreach ($Side in @($obj1, $obj2)) {
                $Strength = $Side.grantControls.authenticationStrength
                if ($Strength -isnot [System.Management.Automation.PSCustomObject]) { continue }
                if ($Strength.id -and $Strength.displayName) { $StrengthNames["$($Strength.id)"] = "$($Strength.displayName)" }
            }
            foreach ($Side in @($obj1, $obj2)) {
                $Strength = $Side.grantControls.authenticationStrength
                if ($Strength -isnot [System.Management.Automation.PSCustomObject]) { continue }
                $Side.grantControls.authenticationStrength = [PSCustomObject]@{
                    displayName = if ($Strength.displayName) { "$($Strength.displayName)" } else { $StrengthNames["$($Strength.id)"] ?? "$($Strength.id)" }
                }
            }
        }

        if ($obj1 -and $obj2) {
            Compare-ObjectsRecursively -Object1 $obj1 -Object2 $obj2
        }

        # 'apps' is excluded above because its ids and versions are Intune's. Only a selected-apps
        # policy names its apps (the group types are filled by Intune), so compare those by identity.
        # A current side read without $expand=apps has no apps (or null, once the baseline engine
        # projects it onto the template's properties), which says nothing. Graph expands none as [].
        $CurrentHasApps = if ($obj2 -is [System.Collections.IDictionary]) { $null -ne $obj2['apps'] } else { $null -ne $obj2.PSObject.Properties['apps'].Value }
        if ($CompareType -contains 'AppProtection' -and $obj1.appGroupType -eq 'selectedPublicApps' -and $obj1.apps -and $CurrentHasApps) {
            $AppIdentities = foreach ($Side in $obj1, $obj2) {
                , @(@(foreach ($App in $Side.apps) { $App.mobileAppIdentifier.bundleId ?? $App.mobileAppIdentifier.packageId ?? $App.mobileAppIdentifier.windowsAppId }) | Sort-Object -Unique)
            }
            if (($AppIdentities[0] -join ', ') -ne ($AppIdentities[1] -join ', ')) {
                $result.Add([PSCustomObject]@{
                        Property      = 'apps'
                        ExpectedValue = $AppIdentities[0] -join ', '
                        ReceivedValue = $AppIdentities[1] -join ', '
                    })
            }
        }

        if ($result.Count -eq 0) {
            return $null
        }
    } else {
        # Process-wide, built once. Reparsing the 18MB collection on every call is what used to put
        # this function over the container's GC heap hard limit - see Get-CIPPIntuneDefinitionIndex.
        # A miss returns $null the way the hashtable this replaced did, but a $null key throws, so
        # every lookup below stays guarded.
        $intuneCollectionIndex = Get-CIPPIntuneDefinitionIndex
        if ($null -eq $intuneCollectionIndex) {
            $intuneCollectionIndex = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
        }

        # Options are indexed by id, so resolving a raw value to its friendly label is a lookup
        # rather than a Where-Object scan over the definition's option list. Values that match no
        # option - and settings that carry none - come back unchanged, which is what every call
        # site did for itself before.
        function Resolve-SettingOptionLabel {
            param (
                $Definition,
                $Value
            )

            if ($null -eq $Value) { return $Value }
            if (-not $Definition -or -not $Definition.options) { return $Value }

            $Label = $null
            if ($Definition.options.TryGetValue("$Value", [ref]$Label) -and $Label) { return $Label }
            return $Value
        }

        # Settings Intune generates per tenant. The Defender onboarding blob embeds the tenant's own
        # workspace identity, so a template captured in one tenant can never match another - it
        # reports drift on every run, remediation cannot resolve it, and the comparison shows a
        # friendly option name on one side against a raw identifier on the other.
        $tenantSpecificSettings = @(
            'device_vendor_msft_windowsadvancedthreatprotection_onboarding',
            'device_vendor_msft_windowsadvancedthreatprotection_onboarding_fromconnector',
            'device_vendor_msft_windowsadvancedthreatprotection_offboarding',
            'device_vendor_msft_windowsadvancedthreatprotection_offboarding_fromconnector'
        )

        # Recursive function to process group setting collections at any depth
        function Expand-GroupSettingChildren {
            param(
                [Parameter(Mandatory = $true)]
                $Children,
                [Parameter(Mandatory = $true)]
                [string]$Source,
                [Parameter(Mandatory = $true)]
                $IntuneCollectionIndex
            )

            $results = [System.Collections.Generic.List[PSCustomObject]]::new()

            foreach ($child in $Children) {
                # Null children and null settingDefinitionIds occur in malformed or
                # partially-captured templates. A $null hashtable index throws, and an
                # id-less child is un-deployable (Graph drops it on write) - comparing
                # it guarantees permanent phantom drift, so skip it entirely.
                if ($null -eq $child -or -not "$($child.settingDefinitionId)") { continue }
                $childIntuneObj = $IntuneCollectionIndex[$child.settingDefinitionId]
                $childLabel = if (${childIntuneObj}?.displayName) {
                    $childIntuneObj.displayName
                } else {
                    $child.settingDefinitionId
                }

                switch ($child.'@odata.type') {
                    '#microsoft.graph.deviceManagementConfigurationGroupSettingCollectionInstance' {
                        if ($child.groupSettingCollectionValue) {
                            foreach ($groupValue in $child.groupSettingCollectionValue) {
                                if ($groupValue.children) {
                                    $nestedResults = Expand-GroupSettingChildren -Children $groupValue.children -Source $Source -IntuneCollectionIndex $IntuneCollectionIndex
                                    foreach ($nr in $nestedResults) { $results.Add($nr) }
                                }
                            }
                        }
                    }
                    '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance' {
                        $childValue = $null
                        if ($child.choiceSettingValue?.value) {
                            $childValue = Resolve-SettingOptionLabel -Definition $childIntuneObj -Value $child.choiceSettingValue.value
                        }

                        $results.Add([PSCustomObject]@{
                                Key    = "GroupChild-$($child.settingDefinitionId)"
                                Label  = $childLabel
                                Value  = $childValue
                                Source = $Source
                            })
                    }
                    '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance' {
                        $childValue = $null
                        if ($null -ne $child.simpleSettingValue -and $null -ne $child.simpleSettingValue.value) {
                            $childValue = $child.simpleSettingValue.value
                        }

                        $results.Add([PSCustomObject]@{
                                Key    = "GroupChild-$($child.settingDefinitionId)"
                                Label  = $childLabel
                                Value  = $childValue
                                Source = $Source
                            })
                    }
                    '#microsoft.graph.deviceManagementConfigurationChoiceSettingCollectionInstance' {
                        if ($child.choiceSettingCollectionValue) {
                            $values = [System.Collections.Generic.List[string]]::new()
                            foreach ($choiceValue in $child.choiceSettingCollectionValue) {
                                $values.Add((Resolve-SettingOptionLabel -Definition $childIntuneObj -Value $choiceValue.value))
                            }
                            $childValue = ($values | Sort-Object) -join ', '

                            $results.Add([PSCustomObject]@{
                                    Key    = "GroupChild-$($child.settingDefinitionId)"
                                    Label  = $childLabel
                                    Value  = $childValue
                                    Source = $Source
                                })
                        }
                    }
                    '#microsoft.graph.deviceManagementConfigurationSimpleSettingCollectionInstance' {
                        if ($child.simpleSettingCollectionValue) {
                            $values = [System.Collections.Generic.List[object]]::new()
                            foreach ($simpleValue in $child.simpleSettingCollectionValue) {
                                $values.Add($simpleValue.value)
                            }
                            $childValue = ($values | Sort-Object) -join ', '

                            $results.Add([PSCustomObject]@{
                                    Key    = "GroupChild-$($child.settingDefinitionId)"
                                    Label  = $childLabel
                                    Value  = $childValue
                                    Source = $Source
                                })
                        }
                    }
                    default {
                        # Unknown setting type - could add logging here if needed
                    }
                }

                # Also process any children within choice setting values
                if ($child.choiceSettingValue?.children) {
                    $nestedResults = Expand-GroupSettingChildren -Children $child.choiceSettingValue.children -Source $Source -IntuneCollectionIndex $IntuneCollectionIndex
                    foreach ($nr in $nestedResults) { $results.Add($nr) }
                }
            }

            return $results
        }

        # Process reference object settings. Piping $null runs the block once with a null
        # $_, which crashes the collection index lookup - filter those out up front.
        # Items whose settingInstance has no settingDefinitionId are un-deployable
        # template artifacts - Graph requires definition ids and silently drops such
        # instances on write, so comparing them guarantees permanent phantom drift.
        $referenceItems = $ReferenceObject.settings | Where-Object { $_ -and $_.settingInstance -and "$($_.settingInstance.settingDefinitionId)" } | ForEach-Object {
            $settingInstance = $_.settingInstance
            $intuneObj = if ($null -ne $settingInstance.settingDefinitionId) { $intuneCollectionIndex[$settingInstance.settingDefinitionId] } else { $null }
            $tempOutput = switch ($settingInstance.'@odata.type') {
                '#microsoft.graph.deviceManagementConfigurationGroupSettingCollectionInstance' {
                    if ($null -ne $settingInstance.groupSettingCollectionValue) {
                        $groupResults = [System.Collections.Generic.List[PSCustomObject]]::new()
                        foreach ($groupValue in $settingInstance.groupSettingCollectionValue) {
                            if ($groupValue.children -is [System.Array]) {
                                $childResults = Expand-GroupSettingChildren -Children $groupValue.children -Source 'Reference' -IntuneCollectionIndex $intuneCollectionIndex
                                foreach ($cr in $childResults) { $groupResults.Add($cr) }
                            }
                        }
                        # Return the results from the recursive processing
                        $groupResults
                    }
                }
                default {
                    if ($settingInstance.simpleSettingValue?.value) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        $value = $settingInstance.simpleSettingValue.value
                        [PSCustomObject]@{
                            Key    = "Simple-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = $value
                            Source = 'Reference'
                        }
                    } elseif ($settingInstance.simpleSettingCollectionValue) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        $values = @($settingInstance.simpleSettingCollectionValue | ForEach-Object { $_.value })
                        [PSCustomObject]@{
                            Key    = "Simple-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = ($values | Sort-Object) -join ', '
                            Source = 'Reference'
                        }
                    } elseif ($settingInstance.choiceSettingValue?.value) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }

                        $value = Resolve-SettingOptionLabel -Definition $intuneObj -Value $settingInstance.choiceSettingValue.value

                        [PSCustomObject]@{
                            Key    = "Choice-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = $value
                            Source = 'Reference'
                        }

                        # Recurse into children of choice settings (e.g. firewall profile sub-settings)
                        if ($settingInstance.choiceSettingValue.children) {
                            $childResults = Expand-GroupSettingChildren -Children $settingInstance.choiceSettingValue.children -Source 'Reference' -IntuneCollectionIndex $intuneCollectionIndex
                            foreach ($cr in $childResults) { $cr }
                        }
                    } elseif ($settingInstance.choiceSettingCollectionValue) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        $values = [System.Collections.Generic.List[string]]::new()
                        foreach ($choiceValue in $settingInstance.choiceSettingCollectionValue) {
                            $values.Add((Resolve-SettingOptionLabel -Definition $intuneObj -Value $choiceValue.value))
                        }
                        [PSCustomObject]@{
                            Key    = "Choice-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = ($values | Sort-Object) -join ', '
                            Source = 'Reference'
                        }
                    } else {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        [PSCustomObject]@{
                            Key    = "Unknown-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = 'This setting could not be resolved'
                            Source = 'Reference'
                        }
                    }
                }
            }
            $tempOutput
        }

        # Process difference object settings
        $differenceItems = $DifferenceObject.settings | Where-Object { $_ -and $_.settingInstance -and "$($_.settingInstance.settingDefinitionId)" } | ForEach-Object {
            $settingInstance = $_.settingInstance
            $intuneObj = if ($null -ne $settingInstance.settingDefinitionId) { $intuneCollectionIndex[$settingInstance.settingDefinitionId] } else { $null }
            $tempOutput = switch ($settingInstance.'@odata.type') {
                '#microsoft.graph.deviceManagementConfigurationGroupSettingCollectionInstance' {
                    if ($null -ne $settingInstance.groupSettingCollectionValue) {
                        $groupResults = [System.Collections.Generic.List[PSCustomObject]]::new()
                        foreach ($groupValue in $settingInstance.groupSettingCollectionValue) {
                            if ($groupValue.children -is [System.Array]) {
                                $childResults = Expand-GroupSettingChildren -Children $groupValue.children -Source 'Difference' -IntuneCollectionIndex $intuneCollectionIndex
                                foreach ($cr in $childResults) { $groupResults.Add($cr) }
                            }
                        }
                        # Return the results from the recursive processing
                        $groupResults
                    }
                }
                default {
                    if ($settingInstance.simpleSettingValue?.value) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        $value = $settingInstance.simpleSettingValue.value
                        [PSCustomObject]@{
                            Key    = "Simple-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = $value
                            Source = 'Difference'
                        }
                    } elseif ($settingInstance.simpleSettingCollectionValue) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        $values = @($settingInstance.simpleSettingCollectionValue | ForEach-Object { $_.value })
                        [PSCustomObject]@{
                            Key    = "Simple-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = ($values | Sort-Object) -join ', '
                            Source = 'Difference'
                        }
                    } elseif ($settingInstance.choiceSettingValue?.value) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }

                        $value = Resolve-SettingOptionLabel -Definition $intuneObj -Value $settingInstance.choiceSettingValue.value

                        [PSCustomObject]@{
                            Key    = "Choice-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = $value
                            Source = 'Difference'
                        }

                        # Recurse into children of choice settings (e.g. firewall profile sub-settings)
                        if ($settingInstance.choiceSettingValue.children) {
                            $childResults = Expand-GroupSettingChildren -Children $settingInstance.choiceSettingValue.children -Source 'Difference' -IntuneCollectionIndex $intuneCollectionIndex
                            foreach ($cr in $childResults) { $cr }
                        }
                    } elseif ($settingInstance.choiceSettingCollectionValue) {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        $values = [System.Collections.Generic.List[string]]::new()
                        foreach ($choiceValue in $settingInstance.choiceSettingCollectionValue) {
                            $values.Add((Resolve-SettingOptionLabel -Definition $intuneObj -Value $choiceValue.value))
                        }
                        [PSCustomObject]@{
                            Key    = "Choice-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = ($values | Sort-Object) -join ', '
                            Source = 'Difference'
                        }
                    } else {
                        $label = if (${intuneObj}?.displayName) {
                            $intuneObj.displayName
                        } else {
                            $settingInstance.settingDefinitionId
                        }
                        [PSCustomObject]@{
                            Key    = "Unknown-$($settingInstance.settingDefinitionId)"
                            Label  = $label
                            Value  = 'This setting could not be resolved'
                            Source = 'Difference'
                        }
                    }
                }
            }
            $tempOutput
        }

        $result = [System.Collections.Generic.List[PSObject]]::new()

        $refItemsByKey = @{}
        foreach ($item in $referenceItems) { $refItemsByKey[$item.Key] = $item }
        $diffItemsByKey = @{}
        foreach ($item in $differenceItems) { $diffItemsByKey[$item.Key] = $item }

        $allKeys = @($refItemsByKey.Keys) + @($diffItemsByKey.Keys) | Sort-Object -Unique

        foreach ($key in $allKeys) {
            $refItem = $refItemsByKey[$key]
            $diffItem = $diffItemsByKey[$key]

            $settingId = $key
            if ($key -like 'Simple-*') {
                $settingId = $key.Substring(7)
            } elseif ($key -like 'Choice-*') {
                $settingId = $key.Substring(7)
            } elseif ($key -like 'GroupChild-*') {
                $settingId = $key.Substring(11)
            } elseif ($key -like 'Unknown-*') {
                $settingId = $key.Substring(8)
            }

            if ($settingId -in $tenantSpecificSettings) { continue }

            $settingDefinition = $intuneCollectionIndex[$settingId]

            $refRawValue = if ($refItem) { $refItem.Value } else { $null }
            $diffRawValue = if ($diffItem) { $diffItem.Value } else { $null }

            $refValue = $refRawValue
            $diffValue = $diffRawValue

            # Only strings are option ids, so anything else stays as captured. -is [string] is false
            # for $null, which covers the setting being absent from one side.
            if ($refRawValue -is [string]) {
                $refValue = Resolve-SettingOptionLabel -Definition $settingDefinition -Value $refRawValue
            }

            if ($diffRawValue -is [string]) {
                $diffValue = Resolve-SettingOptionLabel -Definition $settingDefinition -Value $diffRawValue
            }

            $label = if ($null -ne $settingDefinition -and $null -ne $settingDefinition.displayName) {
                $settingDefinition.displayName
            } elseif ($refItem) {
                $refItem.Label
            } elseif ($diffItem) {
                $diffItem.Label
            } else {
                $key
            }

            # Flag when values differ or the setting exists on only one side; a setting present on both sides with equal (even null) values is compliant
            $presenceMismatch = ($null -eq $refItem) -xor ($null -eq $diffItem)
            if ($refRawValue -ne $diffRawValue -or $presenceMismatch) {
                $result.Add([PSCustomObject]@{
                        Property      = $label
                        ExpectedValue = $refValue
                        ReceivedValue = $diffValue
                    })
            }
        }

        return $result
    }
    return $result
}
