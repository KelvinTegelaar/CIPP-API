# Get-CIPPSchedulerBlockedCommands lists helpers that are not meant to run as a scheduled task. A command that
# CIPP's own code or pages schedule must never be on it, or that feature stops at its next run.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:ModulesRoot = Join-Path $BackendRoot 'Modules'
    $script:FrontendRoot = Join-Path (Split-Path -Parent $BackendRoot) 'frontend/src'
    . (Join-Path $script:ModulesRoot 'CIPPCore/Public/Tools/Get-CIPPSchedulerBlockedCommands.ps1')
    $script:Blocked = Get-CIPPSchedulerBlockedCommands
    $script:Helpers = @(
        'Start-AppPackageCleanup', 'Start-BackupRetentionCleanup', 'Start-CIPPGraphSubscriptionRenewalTimer', 'Start-CIPPManagedBaselineSyncTimer', 'Start-CIPPStatsTimer', 'Start-ContainerUpdateCheck', 'Start-InstanceHealthSample', 'Start-LogRetentionCleanup'
        'Start-ReportAttachmentRetentionCleanup', 'Start-SAMCredentialMonitorTimer', 'Start-TableCleanup', 'Start-WebhookOrchestrator', 'Invoke-CippGraphWebhookRenewal', 'Sync-CippContainerUpdateState', 'Set-CIPPOffloadFunctionTriggers', 'Initialize-CIPPAuth'
        'Get-CIPPAsyncDeployment', 'New-CIPPAsyncDeployment', 'Set-CIPPAsyncDeploymentStatus', 'Set-CIPPAsyncDeploymentStep', 'Add-CIPPAsyncDeploymentStep', 'ConvertFrom-CIPPLicenseAuditEvent', 'Get-CIPPAppApprovalPermissions', 'Get-CIPPStandardsTemplateScope'
        'Invoke-CippMcpApiRequest', 'Get-CippMcpToolResult', 'Get-CIPPTenantLookup', 'Grant-CippAppGraphConsent', 'New-CIPPSSOApp', 'Update-CIPPSSOPreconsent'
        'Set-CippMcpResourcePreAuth', 'Set-CIPPMCPClientApp', 'New-CIPPMcpResourceApp', 'Compare-CIPPSAMCredentialSnapshot', 'Get-CIPPAppPackageStorage'
        'Get-CIPPSharePointCopyJobQueueLogs', 'Get-CIPPIntuneReportExportRows', 'New-CIPPGraphSubscription', 'Get-ApplicationInsightsQuery', 'Send-CIPPAlert'
        'Set-CIPPFeatureFlag', 'Clear-CippDurables', 'Set-CIPPIntuneTemplate', 'Import-CommunityTemplate', 'Import-CIPPBaselineTemplate', 'Invoke-CippWebhookProcessing'
        'Test-CIPPAccessUserRole', 'Set-CIPPSharePointLibraryCopyOperation', 'Get-CIPPSharePointLibraryCopyOperation', 'Update-CIPPSharePointLibraryCopyStatus', 'New-CippStandardsDriftClone', 'Get-CIPPReusableSettingsFromPolicy', 'Repair-CIPPIntuneTemplateNesting'
        'Start-UpdateTokensTimer', 'Set-CIPPGDAPAutoExtend', 'Set-CIPPGDAPInviteGroups', 'New-CIPPApplicationCopy', 'Clear-CIPPQueueData', 'Test-CIPPRerun', 'New-CIPPRestoreTask', 'Send-CIPPStats', 'Get-CIPPSharePointCopyJobProgress'
        'Get-TenantProperties', 'Get-CippApiClient', 'Test-CIPPAccessPermissions', 'Test-CIPPGDAPRelationships', 'New-CIPPReportAttachmentLink', 'Repair-CIPPTable', 'Push-CIPPTemplateToRepo', 'Push-CIPPBaselineToRepo', 'Export-CIPPBaselineTemplate'
        'Add-CIPPWin32LobAppContent', 'Add-CIPPPackagedApplication', 'Test-CIPPAccess', 'Send-CIPPScheduledTaskAlert', 'Test-CIPPAuditLogRules', 'Invoke-CippPartnerWebhookProcessing'
        'Get-CIPPStatsLicenseTotals', 'Get-CIPPStatsEnterpriseApps', 'Get-CIPPStatsAutopilotModels', 'Get-CIPPStatsBaselines', 'Get-DeltaQueryUrl', 'Get-CippProtectedAppId'
    )
}

Describe 'Scheduler blocked commands' {
    It 'lists the instance, sign-in, template, role lookup and copy operation helpers' {
        $CoreFunctions = (Get-ChildItem -Path (Join-Path $script:ModulesRoot 'CIPPCore/Public') -Filter '*.ps1' -File -Recurse).BaseName
        $Missing = foreach ($Name in $script:Helpers) {
            if ($Name -notin $script:Blocked -or $Name -notin $CoreFunctions) { $Name }
        }
        $Missing | Should -BeNullOrEmpty
    }

    It 'keeps those helpers out of the scheduler form' {
        $Form = [System.IO.File]::ReadAllText((Join-Path $script:ModulesRoot 'CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Scheduler/Invoke-ListFunctionParameters.ps1'))
        $HiddenByName = [regex]::Matches([regex]::Match($Form, '\$TemporaryBlacklist\s*=.*').Value, "'([\w-]+)'").ForEach({ $_.Groups[1].Value })
        $Checked = 0
        $Offered = foreach ($File in Get-ChildItem -Path (Join-Path $script:ModulesRoot 'CIPPCore/Public') -Filter '*.ps1' -File -Recurse) {
            if ($File.BaseName -notin $script:Helpers) { continue }
            $Checked++
            $Definition = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null).Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)
            $Tag = ([string]$Definition.GetHelpContent().Functionality).Trim()
            if ($File.BaseName -notin $HiddenByName -and $Tag -notin 'entryPoint', 'internal' -and $Tag -notmatch 'Entrypoint') { $File.BaseName }
        }
        $Checked | Should -Be $script:Helpers.Count
        $Offered | Should -BeNullOrEmpty
    }

    It 'lists no command that CIPP schedules itself' {
        $Literal = [regex]("(?i)['""](" + (($script:Blocked.ForEach({ [regex]::Escape($_) })) -join '|') + ")['""]")
        $Scanned = 0
        $Offenders = @(
            foreach ($File in Get-ChildItem -Path $script:ModulesRoot -Filter '*.ps1' -File -Recurse) {
                if ($File.Name -eq 'Get-CIPPSchedulerBlockedCommands.ps1') { continue }
                $Text = [System.IO.File]::ReadAllText($File.FullName)
                if ($Text -notmatch 'Add-CIPPScheduledTask') { continue }
                $Scanned++
                foreach ($Match in $Literal.Matches($Text)) { "$($File.Name): $($Match.Groups[1].Value)" }
            }
            foreach ($File in Get-ChildItem -Path $script:FrontendRoot -Include '*.jsx', '*.js' -File -Recurse) {
                $Text = [System.IO.File]::ReadAllText($File.FullName)
                if ($Text -notmatch '/api/AddScheduledItem') { continue }
                $Scanned++
                foreach ($Match in [regex]::Matches($Text, '(?i)\bcommand:\s*\{[^}]*?value:\s*[`''"]([\w-]+)[`''"]')) {
                    if ($Match.Groups[1].Value -in $script:Blocked) { "$($File.Name): $($Match.Groups[1].Value)" }
                }
            }
        )
        $Scanned | Should -BeGreaterThan 40
        $Offenders | Should -BeNullOrEmpty
    }
}
