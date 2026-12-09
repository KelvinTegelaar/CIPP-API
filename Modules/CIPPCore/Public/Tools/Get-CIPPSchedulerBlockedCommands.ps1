function Get-CIPPSchedulerBlockedCommands {
    <#
    .SYNOPSIS
        Returns the list of commands that are blocked from execution via the CIPP scheduler.
    .DESCRIPTION
        Prevents privilege escalation and credential exfiltration by blocking functions that
        return tokens, secrets, keys, credentials, tenant lists, or perform SAM/CPV configuration
        from being executed as user-scheduled tasks.
    #>
    [CmdletBinding()]
    param()

    return @(
        # Token & authentication functions - would exfiltrate access/refresh tokens
        'Get-GraphToken'
        'Get-GraphTokenFromCert'
        'New-CIPPCertificateAssertion'
        'Get-ClassicAPIToken'
        'Get-CIPPAzIdentityToken'
        'Get-CIPPAuthentication'
        'New-CIPPAzServiceSAS'
        'New-GraphPOSTRequest'
        'New-GraphGetRequest'
        'New-GraphBulkRequest'
        'New-ExoRequest'
        'New-ExoBulkRequest'
        'New-TeamsRequestV2'
        'New-ClassicAPIGetRequest'
        'Invoke-CIPPRestMethod'
        'Invoke-GitHubApiRequest'
        'New-CIPPAzStorageRequest'
        'New-CippCoreRequest'
        'New-CIPPDbRequest'
        'New-DeviceLogin'
        'Clear-CippTokenCache'
        'Remove-CIPPDirectTenantToken'
        'Remove-CIPPPartnerTenant'

        # Env
        'Set-CIPPEnvVarBackup'

        # Az Functions cmdlet
        'Get-CIPPAzFunctionAppSetting'
        'Get-CIPPAzFunctionAppSubId'
        'Update-CIPPAzFunctionAppSetting'
        'New-CIPPAzRestRequest'

        # Extension authentication tokens
        'Get-GradientToken'
        'Get-HaloToken'
        'Invoke-SyncroRequest'
        'Get-NinjaOneToken'
        'Get-NinjaOneUserToken'
        'Invoke-NinjaOneDeviceWebhook'
        'Get-SherwebAuthentication'
        'Invoke-ExternalCSPRequest'
        'Get-HIBPAuth'

        # Secret & key material
        'Get-CippKeyVaultSecret'
        'Set-CippKeyVaultSecret'
        'Remove-CippKeyVaultSecret'
        'Get-CIPPSAMCertificate'
        'Get-CIPPSAMCertificateVersions'
        'New-CIPPSAMCertificate'
        'Set-CIPPSAMCertificate'
        'Update-CIPPSAMCertificate'
        'ConvertTo-CIPPSAMCertificateInfo'
        'Update-CIPPSAMSecret'
        'Set-CIPPSAMCredentialRecord'
        'Get-ExtensionAPIKey'
        'Set-ExtensionAPIKey'
        'Remove-ExtensionAPIKey'
        'Get-CIPPOmaSettingDecryptedValue'
        'Get-CIPPVapidKeys'
        'Get-CIPPAppPackageStorage'

        # End-tenant secret material - recovery keys & admin passwords, PostExecution would exfiltrate them
        'Get-CIPPLAPSPassword'
        'Get-CIPPMacOSLapsPassword'
        'Get-CIPPBitlockerKey'
        'Search-CIPPBitlockerKeys'
        'Get-CIPPFileVaultKey'
        'Get-CIPPBiosPassword'

        # SAM/CPV & app registration configuration - privilege escalation / token theft vectors
        'Set-CIPPCPVConsent'
        'Add-CIPPApplicationPermission'
        'Add-CIPPDelegatedPermission'
        'Update-CippSamPermissions'
        'Set-CIPPSAMAdminRoles'
        'Update-CIPPSAMRedirectUri'
        'Update-CIPPSAMCertificateEnvCache'
        'Add-CIPPSSOAppSecret'
        'Set-CIPPSSOEasyAuth'
        'Set-CIPPSSOStoredCredentials'
        'Update-CIPPSSORedirectUri'
        'New-CIPPAPIConfig'
        'Get-CippApiAuth'
        'Set-CippApiAuth'
        'Repair-CippApiIdentifierUri'
        'Grant-CippAppGraphConsent'
        'New-CIPPSSOApp'
        'Update-CIPPSSOPreconsent'
        'Set-CippMcpResourcePreAuth'
        'Set-CIPPMCPClientApp'
        'New-CIPPMcpResourceApp'
        'Compare-CIPPSAMCredentialSnapshot'
        'Start-UpdateTokensTimer'
        'Set-CIPPGDAPAutoExtend'
        'Set-CIPPGDAPInviteGroups'
        'New-CIPPApplicationCopy'

        # CIPP RBAC - would allow privilege escalation within CIPP
        'Get-CIPPAccessRole'
        'Set-CIPPAccessRole'
        'Test-CIPPAccessUserRole'
        'Get-CippApiClient'
        'Test-CIPPAccess'

        # Tenant enumeration - would reveal full tenant list
        'Get-Tenants'
        'Get-CIPPPartnerTenantList'
        'Get-CIPPTenantLookup'
        'Get-TenantProperties'
        'Test-CIPPGDAPRelationships'

        # SAM permission enumeration - exposes which permissions the SAM app holds
        'Get-CippSamPermissions'
        'Get-CIPPRolePermissions'
        'Test-CIPPAccessPermissions'
        'Get-CippProtectedAppId'

        # Direct storage access - bypasses CIPP data access controls
        'Get-CIPPTable'
        'Get-CIPPAzDataTableEntity'
        'Get-AzDataTableEntity'
        'Get-AzDataTable'
        'Add-CIPPAzDataTableEntity'
        'Add-AzDataTableEntity'
        'Update-AzDataTableEntity'
        'Remove-CIPPAzDataTableEntity'
        'Remove-AzDataTable'
        'Get-CIPPAzStorageContainer'
        'Remove-CIPPAzStorageContainer'
        'Get-CIPPAzStorageQueue'
        'Get-CIPPAzStorageQueueMessage'
        'Get-CIPPAzStorageQueueAnalysis'
        'Clear-CIPPAzStorageQueue'
        'Repair-CIPPTable'
        'New-CIPPReportAttachmentLink'
        'Add-CIPPWin32LobAppContent'
        'Add-CIPPPackagedApplication'

        # Reporting-cache helpers - free table, partition and row key parameters reach other tenants and tables
        'Add-CIPPDbItem'
        'Get-CIPPDbItem'
        'Get-CIPPDbItemPage'
        'Update-CIPPDbItem'
        'Remove-CIPPDbItem'
        'Clear-CIPPDbCache'
        'Push-CIPPBackupReplication'
        'Set-CIPPSharePointLibraryCopyOperation'
        'Get-CIPPSharePointLibraryCopyOperation'
        'Update-CIPPSharePointLibraryCopyStatus'
        'Test-CIPPRerun'
        'Test-CIPPAuditLogRules'
        'Get-DeltaQueryUrl'

        # Infrastructure control - denial of service
        'Request-CIPPRestart'

        # Backup & restore
        'Get-CIPPBackup'
        'New-CIPPRestoreTask'

        # Job progress & shared lookups - a free job, template or object id reaches rows outside the task's tenant
        'Get-CIPPAsyncDeployment'
        'New-CIPPAsyncDeployment'
        'Set-CIPPAsyncDeploymentStatus'
        'Set-CIPPAsyncDeploymentStep'
        'Add-CIPPAsyncDeploymentStep'
        'Push-CIPPOffboardingComplete'
        'ConvertFrom-CIPPLicenseAuditEvent'
        'Get-CIPPAppApprovalPermissions'
        'Get-CIPPStandardsTemplateScope'

        # Queueing functions - would allow attackers to create new scheduled tasks with blocked commands
        'Add-CippQueueMessage'
        'New-CippQueueEntry'
        'Set-CippQueueTask'
        'Update-CippQueueEntry'
        'Add-CIPPScheduledTask'
        'Clear-CIPPQueueData'

        # Dispatchers - run a second command or a script taken from their own parameters
        'Push-TableCleanupTask'
        'Push-CIPPOffboardingTask'
        'Push-ExecScheduledCommand'
        'Start-CIPPOrchestrator'
        'Invoke-CippSandboxScript'
        'New-CippCustomScriptExecution'
        'Invoke-CippMcpApiRequest'
        'Get-CippMcpToolResult'

        # Timer & start-up jobs - CIPP runs these itself, outside the scheduler
        'Start-AppPackageCleanup'
        'Start-BackupRetentionCleanup'
        'Start-CIPPGraphSubscriptionRenewalTimer'
        'Start-CIPPManagedBaselineSyncTimer'
        'Start-CIPPStatsTimer'
        'Start-ContainerUpdateCheck'
        'Start-InstanceHealthSample'
        'Start-LogRetentionCleanup'
        'Start-ReportAttachmentRetentionCleanup'
        'Start-SAMCredentialMonitorTimer'
        'Start-TableCleanup'
        'Start-WebhookOrchestrator'
        'Invoke-CippGraphWebhookRenewal'
        'Sync-CippContainerUpdateState'
        'Set-CIPPOffloadFunctionTriggers'
        'Initialize-CIPPAuth'
        'Get-CIPPStatsLicenseTotals'
        'Get-CIPPStatsEnterpriseApps'
        'Get-CIPPStatsAutopilotModels'
        'Get-CIPPStatsBaselines'

        # SAM credentials & notification routing
        'Get-CIPPSAMCredentials'
        'Set-CIPPNotificationConfig'
        'Send-CIPPAlert'
        'Send-CIPPScheduledTaskAlert'

        # Graph helpers with no tenant check or a caller-supplied URL.
        # New-CIPPGraphRetry stays schedulable: the request helper schedules it itself.
        'New-GraphMultiTenantBulkRequest'
        'New-GraphDeltaQuery'
        'New-CIPPMFAConnectorToken'
        'Get-CIPPIntuneReportRows'
        'Get-CIPPAuditLogContent'
        'Get-CIPPSharePointCopyJobQueueLogs'
        'Get-CIPPIntuneReportExportRows'
        'New-CIPPGraphSubscription'
        'Get-ApplicationInsightsQuery'
        'Get-CIPPSharePointCopyJobProgress'
        'Send-CIPPStats'

        # Instance settings & shared templates
        'Set-CIPPFeatureFlag'
        'Clear-CippDurables'
        'Set-CIPPIntuneTemplate'
        'Import-CommunityTemplate'
        'Import-CIPPBaselineTemplate'
        'New-CippStandardsDriftClone'
        'Get-CIPPReusableSettingsFromPolicy'
        'Repair-CIPPIntuneTemplateNesting'
        'Push-CIPPTemplateToRepo'
        'Push-CIPPBaselineToRepo'
        'Export-CIPPBaselineTemplate'
        'Invoke-CippWebhookProcessing'
        'Invoke-CippPartnerWebhookProcessing'
    )
}
