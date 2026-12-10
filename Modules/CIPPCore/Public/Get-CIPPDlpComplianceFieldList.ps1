function Get-CIPPDlpComplianceFieldList {
    <#
    .SYNOPSIS
        Single source of truth for the DLP compliance policy/rule cmdlet parameter allowlists.
    .DESCRIPTION
        The New-/Set-DlpCompliancePolicy and New-/Set-DlpComplianceRule cmdlets accept only a subset of
        the (much larger) set of properties Get-* returns. These allowlists are shared by every code path
        that builds or compares DLP policy params - template creation, deploy, and drift comparison - so
        the accepted fields never diverge between them (divergence here previously caused 'Mode'/'Priority'
        being sent where invalid, etc.).

        Priority is intentionally excluded: Microsoft assigns it per tenant from existing policy ordering,
        so it varies between tenants and must not be captured into, deployed from, or drift-compared.
    .OUTPUTS
        PSCustomObject with the Policy, Rule, RuleConditions, Location and Scope name lists, the names compared only
        when a template states them, Microsoft's rule defaults as it reads them back, how a rule setting is cleared
        (RuleClearing: $null unless ClearWith says otherwise, and the Dependents Microsoft clears with their parent,
        which are never sent or compared while it is off), the defaulted settings reset when a template is silent about
        them, what a capture ignores, may leave at its default, or cannot copy, and the settings CIPP knows it cannot copy
        (CaptureUncopied), which a complete template reports when the live policy or rule has them.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param()

    if ($script:CIPPDlpComplianceFieldList) { return $script:CIPPDlpComplianceFieldList }

    $Scope = @(
        'ExchangeSenderMemberOf', 'ExchangeSenderMemberOfException',
        'OneDriveSharedBy', 'OneDriveSharedByMemberOf', 'ExceptIfOneDriveSharedBy', 'ExceptIfOneDriveSharedByMemberOf'
    )

    $Policy = @(
        'Name', 'Comment', 'Mode',
        'ExchangeLocation',
        'SharePointLocation', 'SharePointLocationException',
        'OneDriveLocation', 'OneDriveLocationException',
        'TeamsLocation', 'TeamsLocationException',
        'EndpointDlpLocation', 'EndpointDlpLocationException',
        'OnPremisesScannerDlpLocation', 'OnPremisesScannerDlpLocationException',
        'ThirdPartyAppDlpLocation', 'ThirdPartyAppDlpLocationException',
        'PowerBIDlpLocation', 'PowerBIDlpLocationException'
        $Scope
    )

    $HashtableConditions = @(
        'HeaderContainsWords', 'HeaderMatchesPatterns', 'ExceptIfHeaderContainsWords', 'ExceptIfHeaderMatchesPatterns',
        'SenderADAttributeContainsWords', 'SenderADAttributeMatchesPatterns', 'RecipientADAttributeContainsWords',
        'RecipientADAttributeMatchesPatterns', 'ExceptIfSenderADAttributeContainsWords', 'ExceptIfSenderADAttributeMatchesPatterns',
        'ExceptIfRecipientADAttributeContainsWords', 'ExceptIfRecipientADAttributeMatchesPatterns'
    )

    $WhenStatedConditions = @(
        'SubjectContainsWords', 'SubjectMatchesPatterns', 'SubjectOrBodyContainsWords', 'SubjectOrBodyMatchesPatterns',
        'SenderDomainIs', 'FromScope', 'MessageSizeOver', 'MessageTypeMatches', 'WithImportance', 'SenderIPRanges',
        'DocumentContainsWords', 'DocumentMatchesPatterns', 'UnscannableDocumentExtensionIs', 'DocumentCreatedBy',
        'HasSenderOverride', 'NonBifurcatingAccessScope', 'DocumentIsPasswordProtected', 'DocumentIsUnsupported',
        'ProcessingLimitExceeded', 'ContentIsNotLabeled', 'AttachmentIsNotLabeled', 'MessageIsNotLabeled', 'ContentIsShared',
        'ExceptIfSubjectContainsWords', 'ExceptIfSubjectMatchesPatterns', 'ExceptIfSubjectOrBodyContainsWords',
        'ExceptIfSubjectOrBodyMatchesPatterns', 'ExceptIfSenderDomainIs', 'ExceptIfRecipientDomainIs', 'ExceptIfSentTo',
        'ExceptIfFromScope', 'ExceptIfMessageSizeOver', 'ExceptIfMessageTypeMatches', 'ExceptIfWithImportance',
        'ExceptIfSenderIPRanges', 'ExceptIfDocumentContainsWords', 'ExceptIfDocumentMatchesPatterns',
        'ExceptIfDocumentNameMatchesWords', 'ExceptIfDocumentNameMatchesPatterns', 'ExceptIfDocumentSizeOver',
        'ExceptIfContentExtensionMatchesWords', 'ExceptIfContentCharacterSetContainsWords',
        'ExceptIfContentPropertyContainsWords', 'ExceptIfUnscannableDocumentExtensionIs',
        'ExceptIfAnyOfRecipientAddressContainsWords', 'ExceptIfAnyOfRecipientAddressMatchesPatterns',
        'ExceptIfHasSenderOverride', 'ExceptIfDocumentIsPasswordProtected', 'ExceptIfDocumentIsUnsupported',
        'ExceptIfProcessingLimitExceeded', 'ExceptIfContentIsShared', 'ExceptIfAccessScope', 'ExceptIfDocumentCreatedBy',
        'ExceptIfSentToMemberOf'
        $HashtableConditions
    )

    # Simple-mode condition/exception parameters, kept as their own list because they are mutually
    # exclusive with AdvancedRule on New-/Set-DlpComplianceRule: a rule built with Purview's Advanced
    # Rule editor carries its entire condition tree in the single AdvancedRule JSON blob, and sending
    # any of these alongside it is rejected (see Resolve-CIPPDlpAdvancedRule).
    $RuleConditions = @(
        'ContentContainsSensitiveInformation', 'ExceptIfContentContainsSensitiveInformation',
        'ContentPropertyContainsWords', 'AccessScope',
        'From', 'FromMemberOf', 'FromAddressContainsWords', 'FromAddressMatchesPatterns',
        'SentTo', 'SentToMemberOf', 'RecipientDomainIs',
        'AnyOfRecipientAddressContainsWords', 'AnyOfRecipientAddressMatchesPatterns',
        'ExceptIfFrom', 'ExceptIfFromMemberOf', 'ExceptIfFromAddressContainsWords',
        'ExceptIfFromAddressMatchesPatterns',
        'ContentExtensionMatchesWords', 'DocumentNameMatchesPatterns',
        'DocumentNameMatchesWords', 'DocumentSizeOver',
        'ContentCharacterSetContainsWords', 'ContentFileTypeMatches'
        $WhenStatedConditions
    )

    $WhenStatedSettings = @(
        'EncryptRMSTemplate', 'RemoveRMSTemplate', 'NotifyAllowOverride', 'NotifyEmailCustomSenderDisplayName',
        'NotifyEmailExchangeIncludeAttachment', 'NotifyEmailOnedriveRemediationActions', 'NotifyUserType',
        'NotifyPolicyTipCustomTextTranslations', 'PrependSubject', 'Quarantine', 'RedirectMessageTo', 'RemoveHeader',
        'SenderAddressLocation', 'EvaluateRulePerComponent', 'NotifyPolicyTipUrl', 'NotifyPolicyTipDisplayOption',
        'NotifyOverrideRequirements', 'SetHeader', 'ApplyHtmlDisclaimer', 'ModifySubject', 'Moderate', 'EndpointDlpRestrictions', 'NotifyEndpointUser'
    )

    # Note: DLP rules have no 'Mode' parameter (that is policy-level). 'Policy' is the parent reference
    # added at deploy time; it is not a comparable setting.
    $Rule = @(
        'Name', 'Policy', 'Comment', 'Disabled', 'AdvancedRule',
        'BlockAccess', 'BlockAccessScope',
        'NotifyUser', 'NotifyEmailCustomText', 'NotifyEmailCustomSubject',
        'NotifyPolicyTipCustomText', 'GenerateAlert', 'AlertProperties',
        'GenerateIncidentReport', 'IncidentReportContent',
        'AddRecipients', 'ReportSeverityLevel', 'RuleErrorAction'
        $WhenStatedSettings
        $RuleConditions
    )

    $RuleDefaults = @{
        Disabled                              = $false
        BlockAccess                           = $false
        BlockAccessScope                      = 'All'
        ReportSeverityLevel                   = 'Low'
        RemoveRMSTemplate                     = $false
        Quarantine                            = $false
        EvaluateRulePerComponent              = $false
        NotifyEmailExchangeIncludeAttachment  = $true
        NotifyEmailOnedriveRemediationActions = 'NotSet'
        NotifyUserType                        = 'NotSet'
        NotifyPolicyTipDisplayOption          = 'Tip'
        NotifyOverrideRequirements            = 'None'
        HasSenderOverride                     = $false
        ExceptIfHasSenderOverride             = $false
        DocumentIsPasswordProtected           = $false
        ExceptIfDocumentIsPasswordProtected   = $false
        DocumentIsUnsupported                 = $false
        ExceptIfDocumentIsUnsupported         = $false
        ProcessingLimitExceeded               = $false
        ExceptIfProcessingLimitExceeded       = $false
        ContentIsNotLabeled                   = $false
        AttachmentIsNotLabeled                = $false
        MessageIsNotLabeled                   = $false
        ContentIsShared                       = $false
        ExceptIfContentIsShared               = $false
        IncidentReportContent                 = 'Default'
    }

    $RuleClearing = @{
        BlockAccess                          = @{ Dependents = @('BlockAccessScope') }
        NotifyUser                           = @{ Dependents = @(
                'NotifyUserType', 'NotifyEmailExchangeIncludeAttachment', 'NotifyPolicyTipDisplayOption', 'NotifyOverrideRequirements',
                'NotifyAllowOverride', 'NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations', 'NotifyPolicyTipUrl',
                'NotifyEmailCustomText', 'NotifyEmailCustomSubject', 'NotifyEmailCustomSenderDisplayName', 'NotifyEmailOnedriveRemediationActions'
            )
        }
        GenerateIncidentReport               = @{ Dependents = @('IncidentReportContent') }
        GenerateAlert                        = @{ Dependents = @('AlertProperties') }
        NotifyEmailExchangeIncludeAttachment = @{ ClearWith = $true }
    }

    $CaptureIgnored = @(
        'AssociatedRules', 'RuleCount', 'tenantFilter', 'ExtendedProperties', 'CompletedLocations', 'CreatedBy',
        'CreationTimeUtc', 'DirectoryObjectVersion', 'DistinguishedName', 'DistributionResults', 'DistributionStatus',
        'DistributionSyncStatus', 'Enabled', 'ErrorMetadata', 'ExchangeObjectId', 'ExchangeVersion', 'ExpectedLocations',
        'ExternalIdentity', 'FailedLocations', 'ForceValidate', 'Guid', 'Id', 'Identity',
        'IsSimulationPolicy', 'IsValid', 'ItemStatistics', 'LastModifiedBy', 'LastStatusUpdateTime',
        'LogicalWorkload', 'MatchedItemsCount', 'Mode(Mode)', 'ModificationTimeUtc', 'ObjectCategory',
        'ObjectClass', 'ObjectVersion', 'OrganizationId', 'OrganizationalUnitRoot', 'OriginatingServer',
        'PolicyRulesMetaData', 'Priority', 'ReadOnly', 'RuleMatchBlob', 'SimulationStatus', 'Summary', 'TopNLocationStatistics',
        'TotalItemsCount', 'UserAdministrativeUnitMembershipMap', 'WhenChanged', 'WhenChangedUTC', 'WhenCreated',
        'WhenCreatedUTC', 'Workload', 'WorkloadStatistics', 'AdvancedRuleBuilderContext', 'ExecutionRuleGuids',
        'ExternalScenarioDependancies', 'ImmutableId', 'IsAdvancedRule', 'MaximumBlobRuleLength', 'ParentPolicyName',
        'RuleXml', 'StorageBindings'
    )

    $CaptureNotCarried = @(
        'TeamsLocation', 'TeamsLocationException', 'EndpointDlpLocation', 'EndpointDlpLocationException',
        'OnPremisesScannerDlpLocation', 'OnPremisesScannerDlpLocationException', 'ThirdPartyAppDlpLocation',
        'ThirdPartyAppDlpLocationException', 'PowerBIDlpLocation', 'PowerBIDlpLocationException', 'AlertProperties'
    )

    $CaptureDefaults = @{
        GlobalListType             = 'None'
        IsColdDataSimulationPolicy = $false
        Mode                       = 'Enforce'
        PolicyCategory             = 'Unknown'
        Type                       = 'Dlp'
        EnforcePortalAccess        = $true
        StopPolicyProcessing       = $false
        RestrictBrowserAccess      = $false
        RestrictWebGrounding       = $false
        MoveToQuarantineLocation   = $false
        SPMoveToQuarantineLocation = $false
        BlockDomainsOrUsers        = $false
    }

    $CaptureUncopied = @(
        'AutoEnableAfter', 'LocationInclusions', 'LocationExclusions', 'ExchangeSender', 'ExchangeSenderException',
        'ExchangeAdaptiveScopes', 'ExchangeAdaptiveScopesException', 'SharePointAdaptiveScopes', 'SharePointAdaptiveScopesException',
        'OneDriveAdaptiveScopes', 'OneDriveAdaptiveScopesException', 'TeamsAdaptiveScopes', 'TeamsAdaptiveScopesException',
        'EndpointDlpAdaptiveScopes', 'EndpointDlpAdaptiveScopesException', 'PolicyRBACScopes', 'PolicyConstraints', 'EnforcementPlanes',
        'Locations', 'RestrictAccess', 'TriggerPowerAutomateFlow',
        'ExchangeOnPremisesLocation', 'SharePointOnPremisesLocation', 'SharePointOnPremisesLocationException', 'EndpointDlpExtendedLocations',
        'ActivationDate', 'ExpiryDate', 'BlockDomains', 'BlockDomainsExcept', 'BlockUsers', 'BlockUsersExcept', 'NotifyPolicyTipCustomDialog',
        'NotifyJustificationCustomText', 'NotifyJustificationCustomTextTranslations', 'ApplyBrandingTemplate', 'EndpointDlpBrowserRestrictions',
        'OnPremisesScannerDlpRestrictions', 'PowerBIDlpRestrictions', 'ThirdPartyAppDlpRestrictions', 'MipRestrictAccess',
        'RedactSensitiveInfo', 'SharedWithDomain', 'ExceptIfSharedWithDomain', 'AttachmentCountOver', 'ContentMissingSensitivityLabel',
        'HasLabelDowngradedFrom', 'MessageLabelChangeDetected', 'HeaderContainsTokens', 'ExceptIfHeaderContainsTokens', 'SenderType',
        'TeamsSharedWithParticipantCategory', 'ExceptIfTeamsSharedWithParticipantCategory', 'UrlContainsText', 'ExceptIfUrlContainsText',
        'AccessedBy', 'AccessedByMemberOf', 'ExceptIfAccessedBy', 'ExceptIfAccessedByMemberOf', 'SharedByIRMUserRisk', 'SharedByIRMAgentRisk',
        'ExceptIfContentFileTypeMatches', 'DeviceManagementType', 'ExceptIfDeviceManagementType'
        $CaptureNotCarried
        $CaptureDefaults.Keys
    )

    $script:CIPPDlpComplianceFieldList = [pscustomobject]@{
        Policy         = $Policy
        Rule           = $Rule
        PolicyLookup   = [System.Collections.Generic.HashSet[string]]::new([string[]]$Policy, [System.StringComparer]::OrdinalIgnoreCase)
        RuleLookup     = [System.Collections.Generic.HashSet[string]]::new([string[]]$Rule, [System.StringComparer]::OrdinalIgnoreCase)
        ComparedWhenStated = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Scope; $WhenStatedSettings; $WhenStatedConditions; 'RestrictAccess'; 'RestrictWebGrounding'), [System.StringComparer]::OrdinalIgnoreCase)
        RuleConditions = $RuleConditions
        RuleDefaults   = $RuleDefaults
        RuleClearing   = $RuleClearing
        RuleClearsRequiringCondition = @('From', 'ExceptIfFrom', 'FromMemberOf', 'SentToMemberOf', 'ExceptIfFromMemberOf', 'ExceptIfSentToMemberOf')
        CaptureIgnored = [System.Collections.Generic.HashSet[string]]::new([string[]]$CaptureIgnored, [System.StringComparer]::OrdinalIgnoreCase)
        CaptureDefaults = $CaptureDefaults
        CaptureNotCarried = [System.Collections.Generic.HashSet[string]]::new([string[]]$CaptureNotCarried, [System.StringComparer]::OrdinalIgnoreCase)
        CaptureUncopied = $CaptureUncopied
        ResetWhenUnstated = @('Disabled', 'BlockAccess', 'BlockAccessScope', 'ReportSeverityLevel')
        Scope          = $Scope
        JoinedRule     = @('IncidentReportContent', 'NotifyAllowOverride', 'NotifyUserType')
        HashtableRule  = @($HashtableConditions; 'SetHeader', 'ApplyHtmlDisclaimer', 'ModifySubject', 'Moderate', 'AddRecipients', 'AlertProperties', 'NotifyEndpointUser')
        Location       = @($Policy -like '*Location*')
        # Valid -Mode input values for New-/Set-DlpCompliancePolicy. Transient/output-only states such as
        # 'PendingDeletion' are NOT accepted as input and must be dropped before deploy.
        ValidPolicyModes = @('Enable', 'TestWithNotifications', 'TestWithoutNotifications', 'Disable')
        CopilotLocationNames = @('470f2276-e011-4e9d-a6ec-20768be3a4b0', 'Copilot.M365')
        CopilotSettings = @('Locations', 'EnforcementPlanes', 'RestrictAccess', 'RestrictWebGrounding')
        StatedOnly = [System.Collections.Generic.HashSet[string]]::new([string[]]@('EndpointDlpRestrictions', 'NotifyEndpointUser'), [System.StringComparer]::OrdinalIgnoreCase)
        BindingWorkloads = [ordered]@{ TeamsLocation = 2048; EndpointDlpLocation = 8192 }
    }
    return $script:CIPPDlpComplianceFieldList
}
