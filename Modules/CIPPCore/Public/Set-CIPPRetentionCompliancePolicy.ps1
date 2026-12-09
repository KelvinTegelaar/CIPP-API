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
        $Headers
    )

    $PolicyAllowedFields = @(
        'Name', 'Comment', 'Enabled', 'RestrictiveRetention',
        'ExchangeLocation', 'ExchangeLocationException',
        'SharePointLocation', 'SharePointLocationException',
        'OneDriveLocation', 'OneDriveLocationException',
        'ModernGroupLocation', 'ModernGroupLocationException',
        'TeamsChannelLocation', 'TeamsChannelLocationException',
        'TeamsChatLocation', 'TeamsChatLocationException',
        'PublicFolderLocation',
        'SkypeLocation', 'SkypeLocationException'
    )
    $RuleAllowedFields = @(
        'Name', 'Policy', 'Comment',
        'RetentionDuration', 'RetentionComplianceAction',
        'ExpirationDateOption', 'PublishComplianceTag',
        'ApplyComplianceTag', 'ContentMatchQuery',
        'ContentDateFrom', 'ContentDateTo'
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
    $PublishTagPrefix = '^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12},'
    $PublishLabel = $RuleHash['PublishComplianceTag'] -replace $PublishTagPrefix, ''
    $LabelName = $RuleHash['ApplyComplianceTag'] ?? $PublishLabel

    try {
        $PolicyPages = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionCompliancePolicy' -Compliance -AsApp -StreamPages -ErrorAction Stop)
        if ($PolicyPages.Count -eq 0 -or $PolicyPages.Where({ $_.Value -isnot [array] }, 'First').Count) {
            throw 'Purview did not return a retention policy list.'
        }
        $ExistingPolicy = @(foreach ($Page in $PolicyPages) { $Page.Value }).Where({ $_.Name -eq $PolicyName }, 'First')[0]
        $ExistingRule = $null
        if ($ExistingPolicy -and $RuleSource) {
            $RulePages = @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RetentionComplianceRule' -Compliance -AsApp -StreamPages -ErrorAction Stop)
            if ($RulePages.Count -eq 0 -or $RulePages.Where({ $_.Value -isnot [array] }, 'First').Count) {
                throw 'Purview did not return a retention rule list.'
            }
            $PolicyRules = @(foreach ($Page in $RulePages) { $Page.Value }).Where({ $_.Policy -eq $ExistingPolicy.Guid })
            $ExistingRule = $PolicyRules[0]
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

    try {
        if ($ExistingPolicy) {
            $SetParams = ConvertTo-CIPPComplianceSetParams -Params $PolicyParams -Identity $PolicyName -AddPrefixFields $LocationFields
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-RetentionCompliancePolicy' -cmdParams $SetParams -Compliance -AsApp -useSystemMailbox $true
            $PolicyResult = "Updated retention compliance policy '$PolicyName' in $TenantFilter."
        } else {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-RetentionCompliancePolicy' -cmdParams $PolicyParams -Compliance -AsApp -useSystemMailbox $true
            $PolicyResult = "Created retention compliance policy '$PolicyName' in $TenantFilter."
        }
    } catch {
        $ErrorData = Get-CippException -Exception $_
        $PolicyResult = "Could not $(if ($ExistingPolicy) { 'update' } else { 'create' }) retention compliance policy '$PolicyName' in $($TenantFilter): $($ErrorData.NormalizedError)"
    }

    # A refused update must not stop an existing rule-less policy from getting its rule.
    if ($RuleSource -and ($ExistingPolicy -or -not $ErrorData)) {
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
                    $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-RetentionComplianceRule' -cmdParams $SetRuleHash -Compliance -AsApp -useSystemMailbox $true
                    $RuleResult = "Updated rule '$($ExistingRule.Name)'."
                }
            } else {
                $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-RetentionComplianceRule' -cmdParams $RuleHash -Compliance -AsApp -useSystemMailbox $true
                $RuleResult = "Created rule $RuleText."
            }
        } catch {
            $ErrorData = Get-CippException -Exception $_
            $RuleResult = "Could not deploy its retention rule $($RuleText): $($ErrorData.NormalizedError)"
        }
        $RuleResult = "$RuleResult$LabelNote"
    }

    $Result = "$PolicyResult $RuleResult".Trim()
    if ($ErrorData) {
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Error -LogData $ErrorData
        throw $Result
    }
    Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info
    return $Result
}
