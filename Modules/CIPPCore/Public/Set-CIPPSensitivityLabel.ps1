function Set-CIPPSensitivityLabel {
    <#
    .SYNOPSIS
        Deploy or update a single sensitivity label (+ optional label policy) in a tenant from a template object.
    .DESCRIPTION
        Single source of truth for sensitivity label deployment, shared by the HTTP deploy endpoint and
        the standard.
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

    # Valid New-Label/Set-Label parameter names (single source of truth, shared with the template endpoint).
    $LabelAllowedFields = Get-CIPPSensitivityLabelField
    $PolicyAllowedFields = @(
        'Name', 'Comment', 'Labels', 'AdvancedSettings', 'Settings',
        'ExchangeLocation', 'ExchangeLocationException',
        'SharePointLocation', 'SharePointLocationException',
        'OneDriveLocation', 'OneDriveLocationException',
        'ModernGroupLocation', 'ModernGroupLocationException',
        'PolicyTemplateInfo'
    )
    $PolicyLocationFields = $PolicyAllowedFields | Where-Object { $_ -like '*Location*' }
    $LabelPolicyAddPrefixed = @('Labels') + $PolicyLocationFields

    # Normalize the read shape (Get-Label LabelActions) into the flat New-/Set-Label parameter shape.
    # Flat manual JSON authored against the deploy schema passes through unchanged.
    $NormalizedLabel = ConvertTo-CIPPSensitivityLabelParams -Label $Template
    $LabelParams = Format-CIPPCompliancePolicyParams -Source $NormalizedLabel -AllowedFields $LabelAllowedFields
    $PolicySource = $Template.PolicyParams
    $LabelName = $LabelParams.Name

    # Rights identities can carry replacement tokens - captured templates hold %defaultdomain% where the
    # source label named its own tenant's domain (see ConvertTo-CIPPSensitivityLabelDomainToken).
    if ("$($LabelParams['EncryptionRightsDefinitions'])" -match '%') {
        $LabelParams['EncryptionRightsDefinitions'] = @($LabelParams['EncryptionRightsDefinitions'] | ForEach-Object {
                if ($_ -is [string] -and $_ -match '%') { Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $_ } else { $_ }
            })
    }

    # -EncryptionRightsDefinitions is a single EncryptionRightsDefinitionsParameter value, not a
    # MultiValuedProperty: several grants travel in ONE string as 'Identity1:Rights;Identity2:Rights'.
    # Sent as a JSON array the AdminApi deserializes it to List[string], which the parameter binder
    # cannot convert ("Cannot convert value System.Collections.Generic.List1[System.String] ...").
    if ($LabelParams.ContainsKey('EncryptionRightsDefinitions')) {
        $RightsEntries = @($LabelParams['EncryptionRightsDefinitions'] | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
        if ($RightsEntries.Count -gt 0) {
            $LabelParams['EncryptionRightsDefinitions'] = $RightsEntries -join ';'
        } else {
            $LabelParams.Remove('EncryptionRightsDefinitions')
        }
    }

    # PswsHashtable parameters need the Exchange.GenericHashTable odata type to bind over the AdminApi.
    if ($LabelParams.ContainsKey('AdvancedSettings')) {
        $LabelParams['AdvancedSettings'] = ConvertTo-CIPPExoHashtable -InputObject $LabelParams['AdvancedSettings']
    }

    # Priority is valid on Set-Label but not New-Label, so it is applied via a dedicated Set-Label call below.
    $LabelPriority = $null
    if ($LabelParams.ContainsKey('Priority')) {
        $LabelPriority = $LabelParams['Priority']
        $LabelParams.Remove('Priority')
    }

    # Label groups read back as ContentType 'None', which New-/Set-Label reject; New-Label takes -IsLabelGroup instead.
    $IsLabelGroup = "$($LabelParams['ContentType'])" -eq 'None'
    if ($IsLabelGroup) { $LabelParams.Remove('ContentType') }

    $ParentLinkError = $null
    try {
        # A custom label color travels as the 'color' advanced setting. Validate the hex format up front
        # so a bad value fails with a clear message instead of an opaque compliance-endpoint error.
        # An empty string is valid: it clears a previously set color.
        if ($LabelParams.ContainsKey('AdvancedSettings')) {
            $ColorValue = $LabelParams['AdvancedSettings']['color']
            if (-not [string]::IsNullOrEmpty("$ColorValue") -and "$ColorValue" -notmatch '^#[0-9A-Fa-f]{6}$') {
                throw "Invalid label color '$ColorValue' in the AdvancedSettings of '$LabelName'. Use a 6-digit hex color like #40E0D0."
            }
        }

        # Template-based encryption is rebuilt in the target tenant from its rights definitions, because the
        # RMS template it was captured against is tenant-scoped and is deliberately dropped when the template
        # is normalized. Without rights definitions Purview has nothing to mint a template from, so fail with
        # something actionable rather than letting the compliance endpoint reject a half-configured label.
        # An explicit template id means the author is targeting a template that already exists here, so the
        # rights definitions are Purview's problem rather than ours.
        if ("$($LabelParams['EncryptionProtectionType'])" -eq 'Template' -and
            $LabelParams['EncryptionEnabled'] -ne $false -and
            -not $LabelParams['EncryptionTemplateId']) {
            $RightsCount = @($LabelParams['EncryptionRightsDefinitions'] | Where-Object { $_ }).Count
            if ($RightsCount -eq 0) {
                throw "Sensitivity label '$LabelName' uses template-based encryption but carries no rights definitions, so its protection cannot be rebuilt in another tenant. Re-create the template from the source label, or add EncryptionRightsDefinitions (e.g. 'AuthenticatedUsers:VIEW,DOCEDIT') to it."
            }
        }

        $ExistingLabels = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-Label' -Compliance -ErrorAction Stop | Select-Object Name, DisplayName, Guid, ImmutableId, DistinguishedName, ParentId)
        $ExistingLabelPolicies = if ($PolicySource) { New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-LabelPolicy' -Compliance -ErrorAction Stop | Select-Object Name, Labels }

        $ExistingLabel = $ExistingLabels.Where({ $_.Name -eq $LabelName }, 'First')[0]
        if (-not $ExistingLabel) {
            $DisplayNameMatches = $ExistingLabels.Where({ $_.DisplayName -eq $LabelName })
            if ($DisplayNameMatches.Count -gt 1) { throw "More than one sensitivity label in $TenantFilter has the display name '$LabelName'. Use the label's unique Name in the template." }
            $ExistingLabel = $DisplayNameMatches[0]
        }
        $LabelIdentity = $ExistingLabel.Name ?? $LabelName

        # ParentId identifies the parent of a sublabel by GUID, which is tenant-scoped in exactly the way an
        # RMS template id is: the source tenant's value addresses nothing here. Re-resolve it against this
        # tenant's labels, and if the parent has not been deployed yet create the label at the top level so
        # one missing parent does not fail the whole deploy.
        if ($LabelParams.ContainsKey('ParentId')) {
            $ParentReference = $LabelParams['ParentId']
            $ParentId = "$($ParentReference.Guid ?? $ParentReference)"
            # Purview migration can give the old parent's GUID to a sublabel.
            $TopLevelLabels = $ExistingLabels.Where({ -not $_.ParentId })
            $ParentInTenant = $TopLevelLabels.Where({ "$($_.Guid)" -eq $ParentId -or "$($_.ImmutableId)" -eq $ParentId }, 'First')[0]

            if (-not $ParentInTenant) {
                # Only usable when the capture recorded a parent name alongside the GUID; Get-Label does not
                # always supply one, hence the fallback below.
                $ParentName = "$($NormalizedLabel.ParentLabelDisplayName ?? $NormalizedLabel.ParentLabelName)".Trim()
                if ($ParentName) {
                    $ParentInTenant = $TopLevelLabels.Where({ $_.Name -eq $ParentName -or $_.DisplayName -eq $ParentName }, 'First')[0]
                }
            }

            if ($ParentInTenant) {
                $LabelParams['ParentId'] = $ParentInTenant.Guid ?? $ParentInTenant.ImmutableId
            } else {
                $LabelParams.Remove('ParentId')
                Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "The parent label for '$LabelName' does not exist in $TenantFilter. Deploy the parent label first to apply the hierarchy." -sev Warning
            }
        }

        if ($ExistingLabel) {
            $UpdateParams = @{}
            foreach ($Key in $LabelParams.Keys) {
                if ($Key -eq 'ParentId') { continue }
                $UpdateParams[$Key] = $LabelParams[$Key]
            }
            $SetParams = ConvertTo-CIPPComplianceSetParams -Params $UpdateParams -Identity $LabelIdentity
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-Label' -cmdParams $SetParams -Compliance -useSystemMailbox $true
            $ExistingParent = $ExistingLabel.ParentId
            if ($LabelParams.ContainsKey('ParentId') -and "$($ExistingParent.Guid ?? $ExistingParent)" -ne "$($LabelParams['ParentId'])") {
                try {
                    $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-Label' -cmdParams @{ Identity = $LabelIdentity; ParentId = $LabelParams['ParentId'] } -Compliance -useSystemMailbox $true
                } catch {
                    $ParentLinkError = $_
                }
            }
            $LabelAction = "Updated sensitivity label '$LabelName' in $TenantFilter."
        } else {
            if ($IsLabelGroup) { $LabelParams['IsLabelGroup'] = $true }
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-Label' -cmdParams $LabelParams -Compliance -useSystemMailbox $true
            $LabelAction = "Created sensitivity label '$LabelName' in $TenantFilter."
        }

        # Priority is Set-Label only (not a New-Label parameter) and is tenant-relative: a value valid in the
        # source tenant can be out of range in the target. Apply it best-effort so an invalid priority never
        # masks an otherwise successful label deployment.
        if ($null -ne $LabelPriority) {
            try {
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-Label' -cmdParams @{ Identity = $LabelIdentity; Priority = $LabelPriority } -Compliance -useSystemMailbox $true
            } catch {
                Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Deployed sensitivity label '$LabelName' but could not set priority $LabelPriority in $($TenantFilter): $($_.Exception.Message)" -sev Warning
            }
        }

        if ($PolicySource) {
            $PolicyHash = Format-CIPPCompliancePolicyParams -Source $PolicySource -AllowedFields $PolicyAllowedFields
            # Settings/AdvancedSettings are PswsHashtable on New-/Set-LabelPolicy; template JSON authors
            # Settings as [key, value] pairs, which the helper also normalizes.
            foreach ($HashtableParam in @('AdvancedSettings', 'Settings')) {
                if ($PolicyHash.ContainsKey($HashtableParam)) {
                    $PolicyHash[$HashtableParam] = ConvertTo-CIPPExoHashtable -InputObject $PolicyHash[$HashtableParam]
                }
            }
            if (-not $PolicyHash.ContainsKey('Labels') -or -not $PolicyHash['Labels']) {
                $PolicyHash['Labels'] = @($LabelIdentity)
            }
            $PolicyName = if ($PolicyHash.ContainsKey('Name') -and -not [string]::IsNullOrWhiteSpace([string]$PolicyHash['Name'])) {
                $PolicyHash['Name']
            } else {
                "$LabelName Policy"
            }
            $PolicyHash['Name'] = $PolicyName

            $ExistingPolicy = @($ExistingLabelPolicies).Where({ $_.Name -eq $PolicyName }, 'First')[0]
            if ($ExistingPolicy) {
                # Resolve aliases to the Name Purview stores, using display names only when unique.
                $PublishedNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($PublishedName in $ExistingPolicy.Labels) {
                    $null = $PublishedNames.Add($PublishedName)
                }
                $NamesByIdentity = @{}
                $NamesByDisplayName = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::InvariantCultureIgnoreCase)
                foreach ($Label in $ExistingLabels) {
                    if (-not $Label.Name) { continue }
                    foreach ($Identity in @($Label.Name, $Label.Guid, $Label.ImmutableId, $Label.DistinguishedName)) {
                        if ($Identity) { $NamesByIdentity["$Identity"] = $Label.Name }
                    }
                    if ($Label.DisplayName -and -not $NamesByDisplayName.TryAdd($Label.DisplayName, $Label.Name)) {
                        $NamesByDisplayName[$Label.DisplayName] = $null
                    }
                }
                $PolicyHash['Labels'] = @(foreach ($RequestedLabel in @($PolicyHash['Labels'])) {
                        if ($PublishedNames.Contains("$RequestedLabel")) { continue }
                        $Name = $NamesByIdentity["$RequestedLabel"] ?? $NamesByDisplayName["$RequestedLabel"]
                        if (-not $PublishedNames.Contains($Name)) { $RequestedLabel }
                    })
                if ($PolicyHash['Labels'].Count -eq 0) { $PolicyHash.Remove('Labels') }
                $SetPolicyHash = ConvertTo-CIPPComplianceSetParams -Params $PolicyHash -Identity $PolicyName -AddPrefixFields $LabelPolicyAddPrefixed
                if ($SetPolicyHash.Count -gt 1) {
                    $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-LabelPolicy' -cmdParams $SetPolicyHash -Compliance -useSystemMailbox $true
                }
            } elseif (-not @($PolicyLocationFields).Where({ $_ -notlike '*Exception' -and $PolicyHash.ContainsKey($_) })) {
                $LabelAction = "$LabelAction It is not published yet: label policy '$PolicyName' does not exist in $TenantFilter and this template names no location to create it with. Deploy the template that creates '$PolicyName' (or create the policy), and the next deploy of this template adds the label to it."
                Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $LabelAction -sev Warning
                if ($ParentLinkError) { throw $ParentLinkError }
                return $LabelAction
            } else {
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-LabelPolicy' -cmdParams $PolicyHash -Compliance -useSystemMailbox $true
            }
        }

        if ($ParentLinkError) { throw $ParentLinkError }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $LabelAction -sev Info
        return $LabelAction
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $msg = "Could not deploy sensitivity label '$LabelName' to $($TenantFilter): $($ErrorMessage.NormalizedError)"
        if ($ParentLinkError -and $_.Exception -ne $ParentLinkError.Exception) {
            $msg = "$msg The parent link also failed: $($ParentLinkError.Exception.Message)"
        }
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $msg -sev Error -LogData $ErrorMessage
        return $msg
    }
}
