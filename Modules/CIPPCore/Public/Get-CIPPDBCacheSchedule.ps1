function Get-CIPPDBCacheSchedule {
    <#
    .SYNOPSIS
        What the nightly cache run collects, in run order, with the license preset each entry needs
    .DESCRIPTION
        An entry with Types is a collection group run by Invoke-CIPPDBCacheCollection; one without is a
        collector (Set-CIPPDBCache<Name>) run as its own task. License is a Test-CIPPStandardLicense preset.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param()
    [ordered]@{
        CopilotUsage                     = @{
            Types = @(
                'CopilotUsageUserDetail'
                'CopilotUserCountSummary'
                'CopilotUserCountTrend'
                'CopilotReadinessActivity'
            )
        }
        Graph                            = @{
            Types = @(
                'Users'
                'Groups'
                'Guests'
                'ServicePrincipals'
                'Apps'
                'AppFederatedCredentials'
                'Devices'
                'Organization'
                'Roles'
                'RoleDefinitions'
                'RoleAssignments'
                'GDAPAccessAssignments'
                'AdministrativeUnits'
                'AdminConsentRequestPolicy'
                'AuthorizationPolicy'
                'AuthenticationMethodsPolicy'
                'SecurityDefaults'
                'DirectoryRecommendations'
                'DirectoryRecommendationConfiguration'
                'CrossTenantAccessPolicy'
                'CrossTenantPartners'
                'DefaultAppManagementPolicy'
                'ActivityBasedTimeoutPolicy'
                'Settings'
                'SecureScore'
                'PIMSettings'
                'Domains'
                'B2BManagementPolicy'
                'DeviceRegistrationPolicy'
                'OAuth2PermissionGrants'
                'AppRoleAssignments'
                'LicenseOverview'
                'ActiveUserDetail'
                'M365AppUserDetail'
                'BitlockerKeys'
                'AdminReportSettings'
                'PeopleInsights'
                'Pronouns'
                'NamePronunciation'
                'PhotoUpdateSettings'
                'OrganizationBranding'
                'HomeRealmDiscoveryPolicy'
                'MobileDeviceManagementPolicies'
                'PermissionGrantPolicies'
                'CopilotAdminSettings'
                'CopilotPolicySettings'
                'SelfServicePurchaseProducts'
                'IntegratedApps'
                'MoeraDmarc'
                'DomainAnalyser'
                'ServiceHealthOverviews'
                'ServiceHealthIssues'
                'MessageCenterMessages'
            )
        }
        MFAState                         = @{}
        ExchangeConfig                   = @{
            License = 'Exchange'
            Types   = @(
                'ExoAntiPhishPolicies'
                'ExoMalwareFilterPolicies'
                'ExoTransportRules'
                'ExoDkimSigningConfig'
                'ExoOrganizationConfig'
                'ExoActiveSyncOrganizationSettings'
                'ExoAcceptedDomains'
                'ExoHostedContentFilterPolicy'
                'ExoHostedOutboundSpamFilterPolicy'
                'ExoQuarantinePolicy'
                'ExoRemoteDomain'
                'ExoSharingPolicy'
                'ExoOrganizationRelationship'
                'ExoAdminAuditLogConfig'
                'ExoPresetSecurityPolicy'
                'ExoTenantAllowBlockList'
                'ExoInboundConnector'
                'ExoProtectionAlert'
                'OwaMailboxPolicy'
                'ReportSubmissionPolicy'
                'ReportSubmissionRule'
                'ExoTransportConfig'
                'ExoHostedConnectionFilterPolicy'
                'ExoExternalInOutlook'
                'ExoOutboundConnector'
                'ExoRoleAssignmentPolicy'
                'ExoAppRoleAssignments'
                'ExoApplicationAccessPolicies'
                'ExoGlobalQuarantinePolicy'
                'ExoOMEConfiguration'
                'ExoIRMConfiguration'
                'ExoMailboxPlans'
                'ExoRetentionPolicyTags'
                'ExoRetentionPolicies'
                'ExoDynamicDistributionGroup'
                'ExoMailContacts'
                'ExoTenantAllowBlockListSpoofItems'
                'ExoPhishSimConfig'
                'ExoSecOpsConfig'
            )
        }
        ExchangeData                     = @{
            License = 'Exchange'
            Types   = @(
                'CASMailboxes'
                'ExoMailboxAuditBypass'
                'MailboxUsage'
                'MailTrafficSummary'
                'OfficeActivations'
                'HVEAccounts'
                'MobileDevices'
            )
        }
        Mailboxes                        = @{ License = 'Exchange' }
        ConditionalAccess                = @{
            License = 'Entra'
            Types   = @(
                'ConditionalAccessPolicies'
                'UserRegistrationDetails'
                'AppCredentialChanges'
                'ServicePrincipalRoleChanges'
                'DelegatedGrantChanges'
                'LicenseChanges'
                'NetworkAccess'
                'NetworkAccessFiltering'
            )
        }
        ServicePrincipalSignInActivities = @{ License = 'Entra' }
        AppCredentialSignInActivities    = @{ License = 'Entra' }
        IdentityProtection               = @{
            License = 'EntraP2'
            Types   = @(
                'RiskyUsers'
                'RiskyServicePrincipals'
                'ServicePrincipalRiskDetections'
                'RiskDetections'
            )
        }
        PIM                              = @{
            License = 'PIM'
            Types   = @(
                'RoleEligibilitySchedules'
                'RoleAssignmentScheduleInstances'
                'RoleManagementPolicies'
                'PIMGroupEligibilitySchedules'
            )
        }
        Intune                          = @{
            License = 'Intune'
            Types   = @(
                'ManagedDevices'
                'IntunePolicies'
                'IntuneApplications'
                'IntuneAssignmentFilters'
                'ManagedDeviceEncryptionStates'
                'ManagedDeviceProtectionStates'
                'IntuneAppProtectionPolicies'
                'IntuneScripts'
                'IntuneReusableSettings'
                'MDEOnboarding'
                'AutopilotDeploymentProfiles'
                'AutopilotDeviceModels'
                'DeviceEnrollmentConfigurations'
                'IntuneDeviceManagementSettings'
                'IntuneDataProcessorOnboarding'
                'IntuneBrandingProfile'
                'ManagedDeviceCleanupRules'
                'DetectedApps'
                'IntuneAppInstallStatus'
                'IntuneNonCompliantSettings'
            )
        }
        Compliance                       = @{
            License = 'Compliance'
            Types   = @(
                'SensitivityLabels'
                'DlpCompliancePolicies'
                'ComplianceRetentionPolicies'
                'ComplianceRetentionRules'
                'ExoDlpSensitiveInfoTypes'
                'ExoLabels'
            )
        }
        Defender                         = @{
            License = 'DefenderVulnerabilityManagement'
            Types   = @(
                'DefenderCVEs'
                'DefenderMachines'
                'DefenderIndicators'
            )
        }
        DefenderForOffice365             = @{
            License = 'DefenderForOffice365'
            Types   = @(
                'ExoSafeLinksPolicies'
                'ExoSafeAttachmentPolicies'
                'ExoAtpPolicyForO365'
                'ExoTeamsProtectionPolicy'
            )
        }
        SharePoint                       = @{
            License = 'SharePoint'
            Types   = @(
                'SPOTenant'
                'SharePointAdminSettings'
                'SharePointUsageReport'
                'SiteActivity'
                'OneDriveUsage'
            )
        }
        SPOSites                         = @{ License = 'SharePoint' }
        SharePointSiteUsage              = @{ License = 'SharePoint' }
        Teams                            = @{
            License = 'Teams'
            Types   = @(
                'CsTeamsMeetingPolicy'
                'CsTeamsClientConfiguration'
                'CsExternalAccessPolicy'
                'CsTenantFederationConfiguration'
                'CsTeamsMessagingPolicy'
                'CsTeamsFilesPolicy'
                'CsTeamsMessagingConfiguration'
                'CsTeamsAppPermissionPolicy'
                'Teams'
                'TeamsActivity'
                'TeamsVoice'
                'TeamsResourceAccounts'
            )
        }
    }
}
