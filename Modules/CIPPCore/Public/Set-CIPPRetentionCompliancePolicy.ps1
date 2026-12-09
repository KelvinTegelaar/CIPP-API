function Set-CIPPRetentionCompliancePolicy {
    <#
    .SYNOPSIS
        Deploy or update a single retention compliance policy (+ optional rule) in a tenant from a template object.
    .DESCRIPTION
        Single source of truth for retention deployment. Both the HTTP deploy endpoint and the standard
        call this so allowlists, location handling, and Set-vs-New decisions live in one place. Uses
        -AsApp for the IPPS calls since retention cmdlets typically aren't reachable through GDAP
        delegated identities.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $TenantFilter,
        [Parameter(Mandatory)] $Template,
        [Parameter(Mandatory)] [string] $APIName,
        $Headers,
        [switch] $PreservationLock
    )

    $PolicyAllowedFields = @(
        'Name', 'Comment', 'Enabled',
        'ExchangeLocation', 'ExchangeLocationException',
        'SharePointLocation', 'SharePointLocationException',
        'OneDriveLocation', 'OneDriveLocationException',
        'ModernGroupLocation', 'ModernGroupLocationException',
        'TeamsChannelLocation', 'TeamsChannelLocationException',
        'TeamsChatLocation', 'TeamsChatLocationException',
        'PublicFolderLocation',
        'SkypeLocation', 'SkypeLocationException'
    )
    $RuleSettings = @(
        'RetentionDuration', 'RetentionComplianceAction',
        'ExpirationDateOption', 'PublishComplianceTag',
        'ApplyComplianceTag', 'ContentMatchQuery',
        'ContentDateFrom', 'ContentDateTo'
    )
    $RuleAllowedFields = @(
        'Name', 'Policy', 'Comment'
        $RuleSettings
    )
    $LocationFields = $PolicyAllowedFields | Where-Object { $_ -like '*Location*' }

    $PolicyParams = Format-CIPPCompliancePolicyParams -Source $Template -AllowedFields $PolicyAllowedFields -LocationFields $LocationFields
    # Stored templates carry the policy comment as 'comments'.
    if (-not $PolicyParams.ContainsKey('Comment') -and -not [string]::IsNullOrWhiteSpace([string]$Template.comments)) {
        $PolicyParams['Comment'] = [string]$Template.comments
    }
    $RuleSource = $Template.RuleParams
    $PolicyName = $PolicyParams.Name
    $ErrorData = $null
    $RuleHash = if ($RuleSource) { Format-CIPPCompliancePolicyParams -Source $RuleSource -AllowedFields $RuleAllowedFields } else { @{} }
    if ($PreservationLock -and (-not $RuleHash -or -not $RuleHash.Keys.Where({ $_ -in $RuleSettings }, 'First'))) {
        $Result = 'Add the retention rule settings to the policy JSON before applying Preservation Lock.'
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Warning
        throw [System.ArgumentException]::new($Result)
    }
    $LockError = $null
    $LockPending = $false
    $PublishTagPrefix = '^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12},'
    $PublishLabel = $RuleHash['PublishComplianceTag'] -replace $PublishTagPrefix, ''
    $LabelName = $RuleHash['ApplyComplianceTag'] ?? $PublishLabel

    try {
        $PolicyPages = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionCompliancePolicy' -Compliance -AsApp -StreamPages -ErrorAction Stop)
        if ($PolicyPages.Count -eq 0 -or $PolicyPages.Where({ $_.Value -isnot [array] }, 'First').Count) {
            throw 'Purview did not return a retention policy list.'
        }
        if ($PreservationLock -and @(foreach ($Page in $PolicyPages) { $Page.Value }).Where({ -not $_.Name -or -not $_.Guid }, 'First').Count) {
            throw 'Microsoft returned an incomplete retention policy list.'
        }
        $ExistingPolicy = @(foreach ($Page in $PolicyPages) { $Page.Value }).Where({ $_.Name -eq $PolicyName }, 'First')[0]
        # A lock on an existing policy is sent alone: an update restarts distribution, and Microsoft refuses a lock until it ends.
        $LockOnly = $PreservationLock -and $ExistingPolicy
        if ($LockOnly -and [string]$ExistingPolicy.RestrictiveRetention -eq 'true') {
            $Result = "Retention compliance policy '$PolicyName' in $TenantFilter already has Preservation Lock. Nothing was changed."
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info
            return $Result
        }
        $ExistingRule = $null
        if ($ExistingPolicy -and $RuleSource) {
            $RulePages = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionComplianceRule' -Compliance -AsApp -StreamPages -ErrorAction Stop)
            if ($RulePages.Count -eq 0 -or $RulePages.Where({ $_.Value -isnot [array] }, 'First').Count) {
                throw 'Purview did not return a retention rule list.'
            }
            $PolicyRules = @(foreach ($Page in $RulePages) { $Page.Value }).Where({ $_.Policy -eq $ExistingPolicy.Guid })
            $ExistingRule = $PolicyRules[0]
        }
        if ($LockOnly -and @(foreach ($Page in $RulePages) { $Page.Value }).Where({ -not $_.Policy }, 'First').Count) {
            throw 'Microsoft returned an incomplete retention rule list.'
        }

        if ($LabelName) {
            $Labels = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-ComplianceTag' -cmdParams @{ Identity = $LabelName } -Compliance -AsApp -ErrorAction Stop)
            $TargetLabel = $Labels.Where({ $_.Name -eq $LabelName -or "$($_.Guid)" -eq $LabelName }, 'First')[0]
            if (-not $TargetLabel.Name) { throw "Retention label '$LabelName' was not found in $TenantFilter." }
            $LabelName = $TargetLabel.Name
            if ($RuleHash.ContainsKey('ApplyComplianceTag')) {
                $RuleHash['ApplyComplianceTag'] = $LabelName
            } else {
                $PublishLabel = $LabelName
            }
            if ($PublishLabel) { $RuleHash['PublishComplianceTag'] = $PublishLabel }
        }

        if ($ExistingRule -and $PublishLabel) {
            $ExistingRule = $PolicyRules.Where({ ($_.PublishComplianceTag -replace $PublishTagPrefix, '') -eq $PublishLabel }, 'First')[0]
            if (-not $ExistingRule) { throw "Retention policy '$PolicyName' already has rules and does not publish '$PublishLabel' in $TenantFilter." }
        } elseif ($ExistingRule.PublishComplianceTag) {
            throw "Rule '$($ExistingRule.Name)' publishes a retention label and cannot be updated."
        }
    } catch {
        $ErrorData = Get-CippException -Exception $_
        $Result = "Could not check retention compliance policy '$PolicyName' in $($TenantFilter): $($ErrorData.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Error -LogData $ErrorData
        throw $Result
    }
    if ($RuleHash['ApplyComplianceTag'] -and ($RuleHash.ContainsKey('ContentDateFrom') -or $RuleHash.ContainsKey('ContentDateTo'))) {
        $Result = "Nothing was deployed to $($TenantFilter): the template limits label '$LabelName' to a date range, and Microsoft does not accept ContentDateFrom or ContentDateTo on a retention rule. To deploy the rule for every date, remove both from the template."
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Error
        throw [System.ArgumentException]::new($Result)
    }

    if ($PreservationLock -and -not $ExistingPolicy -and $LabelName) {
        $Result = "Nothing was deployed to $TenantFilter. To deploy a new retention label policy, turn off Apply Preservation Lock (permanent)."
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Warning
        throw [System.ArgumentException]::new($Result)
    }

    if ($LockOnly) {
        $NotLockedText = "Preservation Lock was not applied to retention compliance policy '$PolicyName' in $TenantFilter, and nothing was changed."
        $RetryText = 'To lock it, change the template to match the tenant, or deploy the template without Preservation Lock and wait until the policy has finished distributing. Then deploy again with Apply Preservation Lock (permanent) turned on.'
        $LiveRule = $ExistingRule
        if (-not $LiveRule) {
            $Result = "$NotLockedText The policy has no retention rule in the tenant. To add it, deploy the template without Preservation Lock and wait until the policy has finished distributing. Then deploy again with Apply Preservation Lock (permanent) turned on."
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Warning
            throw [System.ArgumentException]::new($Result)
        }
        $Differences = @(
            if ($PolicyParams.ContainsKey('Enabled') -and [string]$PolicyParams.Enabled -ne [string]$ExistingPolicy.Enabled) {
                "Enabled is '$($ExistingPolicy.Enabled)' in the tenant and '$($PolicyParams.Enabled)' in the template"
            }
            foreach ($Field in $RuleSettings) {
                if (-not $RuleHash.ContainsKey($Field)) { continue }
                $Live = @($LiveRule.$Field)
                $Requested = @($RuleHash[$Field])
                if (($Live -join "`n") -ne ($Requested -join "`n")) {
                    "$Field is '$($Live -join "', '")' in the tenant and '$($Requested -join "', '")' in the template"
                }
            }
        )
        if ($Differences) {
            $Result = "$NotLockedText The policy in the tenant differs from the template: $($Differences -join '; '). $RetryText"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Warning
            throw [System.ArgumentException]::new($Result)
        }
        $Counted = switch ([string]$LiveRule.ExpirationDateOption) {
            'CreationAgeInDays' { ', counted from when it was created' }
            'ModificationAgeInDays' { ', counted from when it was last modified' }
        }
        $Period = switch ([string]$LiveRule.RetentionDuration) {
            'Unlimited' { 'with no end date' }
            '1' { 'for 1 day' }
            default { "for $_ days" }
        }
        $Permanent = switch ([string]$(if ($LiveRule.RetentionDuration) { $LiveRule.RetentionComplianceAction })) {
            'Keep' { "content is kept $Period$Counted" }
            'KeepAndDelete' { "content is kept $Period$Counted, then deleted" }
            'Delete' { "content is deleted once it is older than $($Period -replace '^for ')$Counted" }
            default { "the retention rule '$($LiveRule.Name)' as it is in the tenant" }
        }
    }

    try {
        if ($LockOnly) {
            $PolicyResult = "Found retention compliance policy '$PolicyName' in $TenantFilter."
        } elseif ($ExistingPolicy) {
            $SetParams = ConvertTo-CIPPComplianceSetParams -Params $PolicyParams -Identity $PolicyName -AddPrefixFields $LocationFields
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-RetentionCompliancePolicy' -cmdParams $SetParams -Compliance -AsApp -useSystemMailbox $true -ErrorAction Stop
            $PolicyResult = "Updated retention compliance policy '$PolicyName' in $TenantFilter."
        } else {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-RetentionCompliancePolicy' -cmdParams $PolicyParams -Compliance -AsApp -useSystemMailbox $true -ErrorAction Stop
            $PolicyResult = "Created retention compliance policy '$PolicyName' in $TenantFilter."
        }
    } catch {
        $ErrorData = Get-CippException -Exception $_
        $PolicyResult = "Could not $(if ($ExistingPolicy) { 'update' } else { 'create' }) retention compliance policy '$PolicyName' in $($TenantFilter): $($ErrorData.NormalizedError)"
    }

    # A refused update must not stop an existing rule-less policy from getting its rule.
    if ($RuleSource -and -not $LockOnly -and ($ExistingPolicy -or -not $ErrorData)) {
        $RuleHash['Policy'] = $PolicyName
        $RuleName = if ($RuleHash.ContainsKey('Name') -and -not [string]::IsNullOrWhiteSpace([string]$RuleHash['Name'])) {
            $RuleHash['Name']
        } else {
            "$PolicyName Rule"
        }
        $LabelNote = if ($LabelName -and $RuleHash.ContainsKey('RetentionDuration')) { " Label '$LabelName' sets how long content is kept, so the template's retention period was not used." }
        if ($LabelName) {
            foreach ($Field in 'Name', 'Comment', 'RetentionDuration') { $RuleHash.Remove($Field) }
            if (-not $RuleHash.ContainsKey('ApplyComplianceTag')) {
                foreach ($Field in 'ContentMatchQuery', 'ContentDateFrom', 'ContentDateTo') { $RuleHash.Remove($Field) }
            }
            $RuleText = "for label '$LabelName'"
        } else {
            $RuleHash['Name'] = $RuleName
            $RuleText = "'$RuleName'"
        }

        try {
            if ($ExistingRule) {
                if ($PublishLabel) {
                    $RuleResult = "Rule '$($ExistingRule.Name)' has nothing to update."
                } else {
                    $SetRuleHash = ConvertTo-CIPPComplianceSetParams -Params $RuleHash -Identity $ExistingRule.Name
                    $SetRuleHash.Remove('Policy') | Out-Null
                    $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-RetentionComplianceRule' -cmdParams $SetRuleHash -Compliance -AsApp -useSystemMailbox $true -ErrorAction Stop
                    $RuleResult = "Updated rule '$($ExistingRule.Name)'."
                }
            } else {
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-RetentionComplianceRule' -cmdParams $RuleHash -Compliance -AsApp -useSystemMailbox $true -ErrorAction Stop
                $RuleResult = "Created rule $RuleText."
            }
        } catch {
            $ErrorData = Get-CippException -Exception $_
            $RuleResult = "Could not deploy its retention rule $($RuleText): $($ErrorData.NormalizedError)"
        }
        $RuleResult = "$RuleResult$LabelNote"
    }

    $Result = "$PolicyResult $RuleResult".Trim()
    if ($PreservationLock -and $ErrorData) {
        $Result = "$Result Preservation Lock was not applied, because the deployment did not complete."
    } elseif ($PreservationLock) {
        $LockIdentity = if ($LockOnly) { [string]$ExistingPolicy.Guid } else { $PolicyName }
        $LockConflict = $false
        $ReadError = $null
        try {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-RetentionCompliancePolicy' -cmdParams @{ Identity = $LockIdentity; RestrictiveRetention = $true } -Compliance -AsApp -useSystemMailbox $true -ErrorAction Stop
        } catch {
            $LockError = Get-CippException -Exception $_
            $LockConflict = $_.Exception.Message -like '*PolicyLockConflictException*'
        }
        try {
            $PolicyRows = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionCompliancePolicy' -cmdParams @{ Identity = $LockIdentity } -Compliance -AsApp -ErrorAction Stop)
            if ($PolicyRows.Count -eq 0 -or -not $PolicyRows[0].Name) { throw 'Microsoft returned no retention policy.' }
            if ($PolicyRows.Count -ne 1 -or ($LockOnly -and [string]$PolicyRows[0].Guid -ne $LockIdentity)) { throw 'Microsoft did not return the requested retention policy.' }
            $LockedPolicy = $PolicyRows[0]
        } catch {
            $ReadError = Get-CippException -Exception $_
        }
        if ($ReadError) {
            $ErrorData = @{ Lock = $LockError; ReadBack = $ReadError }
            $Result = "$Result Could not confirm Preservation Lock. Check the policy in Purview before retrying. $(if ($LockError) { "$($LockError.NormalizedError) " })Reading the policy back failed: $($ReadError.NormalizedError)"
        } elseif ([string]$LockedPolicy.RestrictiveRetention -eq 'true') {
            $Result = if ($LockOnly) {
                "$Result Preservation Lock applied without changing its settings or locations. Now locked: $Permanent. Nobody can disable or delete this policy, remove locations or make it less restrictive."
            } else {
                "$Result Preservation Lock applied. Nobody can disable or delete this policy, remove locations or make it less restrictive."
            }
            if ($LockError) {
                $Result = "$Result Microsoft reported an error while applying it, and the policy was read back as locked."
            }
        } elseif ($LockConflict) {
            $ErrorData = $LockError
            $LockPending = $true
            $Result = "$Result Preservation Lock was not applied yet: Microsoft applies it only after the policy has finished distributing. When it has, deploy again with Apply Preservation Lock (permanent) turned on. CIPP will check the existing policy and rule before requesting the lock."
        } elseif ($LockError) {
            $ErrorData = $LockError
            $Result = "$Result Preservation Lock was not applied: $($LockError.NormalizedError)"
        } else {
            $ErrorData = $LockedPolicy | Select-Object Name, Guid, RestrictiveRetention
            $Result = "$Result Preservation Lock was not applied: Microsoft accepted the request, but the policy read back afterwards is not locked."
        }
    } elseif ([string]$Template.RestrictiveRetention -eq 'true') {
        $Result = "$Result The template has Preservation Lock set, but it was not applied. To apply it, deploy from Deploy Retention Policy with Apply Preservation Lock (permanent) turned on."
    }
    if ($ErrorData) {
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev $(if ($LockPending) { 'Warning' } else { 'Error' }) -LogData $ErrorData
        throw $Result
    }
    Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info -LogData $LockError
    return $Result
}
