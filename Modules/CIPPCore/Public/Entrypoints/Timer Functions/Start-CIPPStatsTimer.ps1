function Start-CIPPStatsTimer {
    <#
    .SYNOPSIS
    Start the CIPP Stats Timer
    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    #These stats are sent to a central server to help us understand how many tenants are using the product, and how many are using the latest version, this information allows the CIPP team to make decisions about what features to support, and what features to deprecate.


    if ($PSCmdlet.ShouldProcess('Start-CIPPStatsTimer', 'Starting CIPP Stats Timer')) {
        if ($env:ApplicationID -ne 'LongApplicationID') {
            $SetupComplete = $true
        }
        $AllTenants = @(Get-Tenants -IncludeAll)
        $TenantCount = $AllTenants.Count
        $DirectAddTenants = @($AllTenants | Where-Object { $_.delegatedPrivilegeStatus -eq 'directTenant' }).Count
        $GDAPTenants = $TenantCount - $DirectAddTenants


        $APIVersion = if ($env:CIPPNG -eq 'true') {
            $env:APP_VERSION
        } else {
            Get-Content (Join-Path $env:CIPPRootPath 'version_latest.txt') | Out-String
        }
        try {
            $Table = Get-CIPPTable -TableName Extensionsconfig
            $RawExt = (Get-CIPPAzDataTableEntity @Table).config | ConvertFrom-Json -Depth 10 -ErrorAction Stop
        } catch {
            $RawExt = @{}
        }

        $FunctionOffloading = try {
            $ConfigTable = Get-CIPPTable -tablename 'Config'
            (Get-CIPPAzDataTableEntity @ConfigTable -Filter "RowKey eq 'OffloadFunctions' and PartitionKey eq 'OffloadFunctions'").state
        } catch { $null }
        $OffloadingEnabled = $false
        [bool]::TryParse($FunctionOffloading, [ref]$OffloadingEnabled) | Out-Null
        $CIPPNG = $env:CIPPNG -eq 'true'

        # Get counts of various entities across all tenants: one key read per tenant per type, since a count read without a type scans the whole table
        $IntunePolicyTypes = @(@(Get-CIPPIntunePolicyListDefinitions).CacheType) + @('IntuneAppProtectionManagedAppPolicies') |
            Where-Object { $_ -match 'Intune' -and $_ -match 'Policies|Policy' } | Sort-Object -Unique
        $counts = foreach ($Type in @('Users', 'Devices', 'Groups', 'ManagedDevices', 'IntuneApplications', 'ConditionalAccessPolicies', 'SensitivityLabels', 'ExoDlpSensitiveInfoTypes', 'ComplianceRetentionPolicies') + $IntunePolicyTypes) {
            Get-CIPPDbItem -TenantFilter AllTenants -CountsOnly -Type $Type
        }
        $userCount = ($counts | Where-Object { $_.RowKey -eq 'Users-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $deviceCount = ($counts | Where-Object { $_.RowKey -eq 'Devices-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $groupsCount = ($counts | Where-Object { $_.RowKey -eq 'Groups-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $managedDevicesCount = ($counts | Where-Object { $_.RowKey -eq 'ManagedDevices-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $policyCount = ($counts | Where-Object { $_.RowKey -match 'Intune' -and $_.RowKey -match 'Policies|Policy' } | Measure-Object -Property DataCount -Sum).Sum
        $deployedApps = ($counts | Where-Object { $_.RowKey -eq 'IntuneApplications-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $caPolicyCounts = @($counts | Where-Object { $_.RowKey -eq 'ConditionalAccessPolicies-Count' })
        $caPolicyCount = ($caPolicyCounts | Measure-Object -Property DataCount -Sum).Sum
        $sensitivityLabelCount = ($counts | Where-Object { $_.RowKey -eq 'SensitivityLabels-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $customSitCount = ($counts | Where-Object { $_.RowKey -eq 'ExoDlpSensitiveInfoTypes-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $retentionPolicyCount = ($counts | Where-Object { $_.RowKey -eq 'ComplianceRetentionPolicies-Count' } | Measure-Object -Property DataCount -Sum).Sum
        $DlpModes = try {
            $DlpRows = Get-CIPPDbItem -TenantFilter allTenants -Type 'DlpCompliancePolicies' -ByTenant
            @(($DlpRows.Values | ForEach-Object { $_.Data } | ConvertFrom-Json).Mode)
        } catch { @() }
        $CustomReportCount = try {
            $ReportsTable = Get-CippTable -tablename 'ReportBuilderTemplates'
            (Get-CIPPAzDataTableEntity @ReportsTable -Filter "PartitionKey eq 'ReportBuilderTemplates'" -Property RowKey).count
        } catch { $null }
        $BaseRoles = @('superadmin', 'admin', 'editor', 'readonly')
        $CustomRoleCount = try {
            $RolesTable = Get-CippTable -tablename 'CustomRoles'
            @(Get-CIPPAzDataTableEntity @RolesTable -Filter "PartitionKey eq 'CustomRoles'" -Property PartitionKey, RowKey | Where-Object { $_.RowKey -notin $BaseRoles }).Count
        } catch { $null }
        $CippUsers = try {
            $UsersTable = Get-CippTable -tablename 'allowedUsers'
            @(Get-CIPPAzDataTableEntity @UsersTable -Property PartitionKey, RowKey, Roles | Where-Object { -not $_.RowKey.StartsWith('_') })
        } catch { @() }
        $CippUserRoles = @($CippUsers.Roles | ConvertFrom-Json -ErrorAction SilentlyContinue)
        $OffboardedUsers = try {
            $OffboardingTable = Get-CippTable -tablename 'OffboardingSnapshots'
            @(Get-CIPPAzDataTableEntity @OffboardingTable -Property PartitionKey, RowKey).Count
        } catch { $null }
        $TemplateRows = try {
            $TemplatesTable = Get-CippTable -tablename 'templates'
            Get-CIPPAzDataTableEntity @TemplatesTable -Property PartitionKey, RowKey
        } catch { $null }
        $TemplateCounts = @{}
        $TemplateRows | Group-Object -Property PartitionKey | ForEach-Object { $TemplateCounts[$_.Name] = $_.Count }
        $CatalogRepositories = try {
            $ReposTable = Get-CippTable -tablename 'CommunityRepos'
            @(Get-CIPPAzDataTableEntity @ReposTable -Filter "PartitionKey eq 'CommunityRepos'" -Property PartitionKey, RowKey).Count
        } catch { $null }
        $ScriptedAlerts = try {
            $TasksTable = Get-CippTable -tablename 'ScheduledTasks'
            @(Get-CIPPAzDataTableEntity @TasksTable -Filter "PartitionKey eq 'ScheduledTask' and (Hidden eq true or Hidden eq 'True')" -Property PartitionKey, RowKey, Command | Where-Object { $_.Command -like 'Get-CippAlert*' }).Count
        } catch { $null }
        $AuditLogAlerts = try {
            $WebhookRulesTable = Get-CippTable -tablename 'WebhookRules'
            @(Get-CIPPAzDataTableEntity @WebhookRulesTable -Filter "PartitionKey eq 'Webhookv2'" -Property PartitionKey, RowKey).Count
        } catch { $null }
        $Standards = @(try { Get-CIPPStandards -TenantFilter allTenants } catch { })
        $uniqueStandardsApplied = Get-CIPPStatsUniqueStandardsApplied -Standards $Standards
        $driftStandardsCount = Get-CIPPStatsDriftStandardsCount -Standards $Standards
        $mobileEnrollment = Get-CIPPStatsMobileEnrollment
        $baselineStats = Get-CIPPStatsBaselines
        $TemplateCounts['Baseline'] = $baselineStats.BaselineCount
        $licenseTotals = Get-CIPPStatsLicenseTotals
        $enterpriseApps = Get-CIPPStatsEnterpriseApps
        $tenantSecurity = Get-CIPPStatsTenantSecurity -Tenants $AllTenants -CACounts $caPolicyCounts
        $autopilotModels = @(Get-CIPPStatsAutopilotModels)

        # Feature flags
        $FeatureFlags = @{}
        Get-CIPPFeatureFlag | Select-Object -Property Id, Enabled | ForEach-Object {
            $FeatureFlags[$_.Id] = $_.Enabled
        }

        # SSO migration status
        $MigrationConfig = try {
            $MigrationTable = Get-CIPPTable -tablename 'SSOMigration'
            Get-CIPPAzDataTableEntity @MigrationTable -Filter "PartitionKey eq 'SSO' and RowKey eq 'MigrationConfig'" -ErrorAction SilentlyContinue
        } catch { $null }
        $MigrationStatus = $MigrationConfig.Status
        # SSO provisioned outside the setup wizard (ARM-level during NG migration) never writes a
        # migration row. Live EasyAuth is authoritative: when it's active and the row is missing or
        # points at a different app, report complete — same rule as Invoke-ExecSSOSetup's Status action.
        if ($CIPPNG -and $env:WEBSITE_AUTH_ENABLED -eq 'True' -and $env:WEBSITE_AUTH_V2_CONFIG_JSON) {
            try {
                $LiveConfig = $env:WEBSITE_AUTH_V2_CONFIG_JSON | ConvertFrom-Json -ErrorAction Stop
                $LiveAppId = $LiveConfig.identityProviders.azureActiveDirectory.registration.clientId
                if ($LiveAppId -and $MigrationConfig.AppId -ne $LiveAppId) {
                    $MigrationStatus = 'complete'
                }
            } catch {
                Write-Information "Could not parse EasyAuth config for SSO stats: $($_.Exception.Message)"
            }
        }

        $SendingObject = [PSCustomObject]@{
            rgid                   = $env:WEBSITE_SITE_NAME
            SetupComplete          = $SetupComplete
            Hosted                 = $env:CIPP_HOSTED -eq 'true'
            SubscriptionId         = Get-CIPPAzFunctionAppSubId
            CIPPNG                 = $CIPPNG
            OffloadingEnabled      = $OffloadingEnabled
            RunningVersionAPI      = $APIVersion.trim()
            CountOfTotalTenants    = $TenantCount
            uid                    = $env:TenantID
            UserCount              = $userCount
            DeviceCount            = $deviceCount
            GroupsCount            = $groupsCount
            ManagedDevicesCount    = $managedDevicesCount
            PolicyCount            = $policyCount
            UniqueStandardsApplied = $uniqueStandardsApplied
            DriftStandardsCount    = $driftStandardsCount
            MobileEnrollment       = $mobileEnrollment
            DeployedApps           = $deployedApps
            CustomReportCount      = $CustomReportCount
            CIPPAPI                = $RawExt.CIPPAPI.Enabled
            Hudu                   = $RawExt.Hudu.Enabled
            Sherweb                = $RawExt.Sherweb.Enabled
            Gradient               = $RawExt.Gradient.Enabled
            NinjaOne               = $RawExt.NinjaOne.Enabled
            haloPSA                = $RawExt.haloPSA.Enabled
            Syncro                 = $RawExt.Syncro.Enabled
            HIBP                   = $RawExt.HIBP.Enabled
            PWPush                 = $RawExt.PWPush.Enabled
            CFZTNA                 = $RawExt.CFZTNA.Enabled
            GitHub                 = $RawExt.GitHub.Enabled
            SuperAdminNG           = $FeatureFlags.SuperAdminNG
            MCPServer              = $FeatureFlags.MCPServer
            SSOMigrationStatus     = $MigrationStatus
            FeatureFlags           = ($FeatureFlags | ConvertTo-Json -Compress)
            BaselineCount          = $baselineStats.BaselineCount
            BaselineTenantCount    = $baselineStats.BaselineTenantCount
            BaselineStandardsCount = $baselineStats.BaselineStandardsCount
            Licenses               = ($licenseTotals | ConvertTo-Json -Compress -Depth 5)
            EnterpriseApps         = ($enterpriseApps | ConvertTo-Json -Compress -Depth 5 -AsArray)
            AutopilotModels        = (ConvertTo-Json -InputObject $autopilotModels -Compress)
            TenantCapabilities     = ($tenantSecurity.TenantCapabilities | ConvertTo-Json -Compress -Depth 5)
            CAPolicies             = $caPolicyCount
            SecuritySettings       = ($tenantSecurity.SecuritySettings | ConvertTo-Json -Compress -Depth 5)
            GDAPTenants            = $GDAPTenants
            DirectAddTenants       = $DirectAddTenants
            UsesCustomRoles        = $CustomRoleCount -gt 0
            CustomRoleCount        = $CustomRoleCount
            AllowedUsers           = $CippUsers.Count
            SuperAdminUsers        = @($CippUserRoles -eq 'superadmin').Count
            AdminUsers             = @($CippUserRoles -eq 'admin').Count
            EditorUsers            = @($CippUserRoles -eq 'editor').Count
            CustomRoleUsers        = @($CippUsers | Where-Object { $_.Roles | ConvertFrom-Json -ErrorAction SilentlyContinue | Where-Object { $_ -notin $BaseRoles } }).Count
            SensitivityLabels      = $sensitivityLabelCount
            CustomSITs             = $customSitCount
            DlpPoliciesEnforced    = @($DlpModes -eq 'Enable').Count
            DlpPoliciesSimulated   = @($DlpModes -like 'TestWith*').Count
            RetentionPolicies      = $retentionPolicyCount
            OffboardedUsers        = $OffboardedUsers
            TemplateCounts         = ($TemplateCounts | ConvertTo-Json -Compress)
            CatalogRepositories    = $CatalogRepositories
            ScriptedAlerts         = $ScriptedAlerts
            AuditLogAlerts         = $AuditLogAlerts
        } | ConvertTo-Json

        # Every instance fires this timer on the same cron, so the post is staggered by a random 1-5 minutes
        # and retried (up to 3 attempts) to keep the whole fleet from hitting the stats host in the same moment.
        $null = Send-CIPPStats -Body $SendingObject
    }
}
