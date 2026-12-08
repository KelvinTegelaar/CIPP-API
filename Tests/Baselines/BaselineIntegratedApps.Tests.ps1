# Integrated apps baselines: the collector's three typed writes, each prepare hook's grading from the cache, and the
# executors' writes (app deploy goes through Invoke-CIPPIntegratedAppTemplate; block and settings write directly).

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CIPPBaselineCacheRows { param($TenantFilter, $Type, $CollectorType, $CollectorArgs, $Fields) }
    function Test-CIPPBaselineCacheCollected { param($TenantFilter, $Type) }
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $TableName) }
    function New-GraphGetRequest { param($uri, $tenantid, $scope, $AsApp, $NoPagination) }
    function New-GraphPOSTRequest { param($uri, $tenantid, $body, $type, $scope, $AsApp) }
    function Add-CIPPDbItem { param($TenantFilter, $Type, $Data, [switch]$AddCount, [switch]$ClearOnEmpty) }
    function Get-CIPPIntegratedApps { param($TenantFilter, $Type, $Query, $NextLink) }
    function Set-CIPPIntegratedApp { param($TenantFilter, $Command, $App, $Members, [switch]$Everyone, $Headers, $APIName) }
    function Invoke-CIPPIntegratedAppTemplate { param($TenantFilter, $Template, $Headers, $APIName, $DeployedApps) }
    function Write-LogMessage { param($API, $tenant, $message, $Sev) }

    . (Join-Path $script:RepoRoot 'Modules/CIPPDB/Public/DBCache/Set-CIPPDBCacheIntegratedApps.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/IntegratedApps/Get-CIPPOutlookAddInUserList.ps1')
    foreach ($Name in 'IntegratedAppDeploy', 'IntegratedAppsBlocked', 'IntegratedAppsOrgSettings') {
        . (Join-Path $script:RepoRoot "Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaseline$($Name)State.ps1")
        . (Join-Path $script:RepoRoot "Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaseline$Name.ps1")
    }

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:TemplateId = '22222222-2222-4222-8222-222222222222'
    function New-TemplateRow { param($Template) [PSCustomObject]@{ RowKey = $script:TemplateId; JSON = ($Template | ConvertTo-Json -Depth 5) } }
    function Invoke-DeployHook {
        param($App = "custom:$($script:TemplateId)", $AssignTo = 'customGroup', $Groups = 'Sales, Support')
        $Variables = [PSCustomObject]@{ app = [PSCustomObject]@{ value = $App; label = 'App' }; AssignTo = [PSCustomObject]@{ value = $AssignTo; label = 'x' }; customGroup = $Groups }
        Get-CIPPBaselineIntegratedAppDeployState -Item ([PSCustomObject]@{ Variables = $Variables }) -TenantFilter $script:Tenant
    }
}

Describe 'Set-CIPPDBCacheIntegratedApps' {
    It 'writes deployed apps, blocked apps and the settings row as three types' {
        $script:Writes = @{}
        Mock Get-CIPPIntegratedApps { [PSCustomObject]@{ Apps = @([PSCustomObject]@{ titleId = "P_$Type" }) } }
        Mock New-GraphGetRequest { [PSCustomObject]@{ settings = [PSCustomObject]@{ areLOBAppsAllowed = $true; areThirdPartyAppsAllowed = $false } } }
        Mock Add-CIPPDbItem { $script:Writes[$Type] = @($Data) }
        Mock Write-LogMessage {}
        Set-CIPPDBCacheIntegratedApps -TenantFilter $script:Tenant
        $script:Writes['IntegratedApps'][0].titleId | Should -Be 'P_deployed'
        $script:Writes['IntegratedAppsBlocked'][0].titleId | Should -Be 'P_blocked'
        $script:Writes['IntegratedAppSettings'][0].areLOBAppsAllowed | Should -BeTrue
        $script:Writes['IntegratedAppSettings'][0].areThirdPartyAppsAllowed | Should -BeFalse
        Should -Invoke Add-CIPPDbItem -ParameterFilter { $Type -eq 'IntegratedApps' -and $ClearOnEmpty } -Times 1 -Exactly
    }
}

Describe 'IntegratedAppDeploy' {
    BeforeEach {
        Mock Test-CIPPBaselineCacheCollected { $true }
        $script:Custom = @{ displayName = 'LOB'; appKind = 'Custom'; custom = @{ manifestId = 'm-1'; version = '1.0.1' }; assignment = @{ type = 'Everyone' } }
    }

    It 'is No Data, never compliant, when no app is picked' {
        $State = Invoke-DeployHook -App ''
        $State.Current | Should -BeNullOrEmpty
        $State.ConfigError | Should -BeTrue
    }

    It 'is No Data, never compliant, when the uploaded custom app is gone' {
        Mock Get-CIPPAzDataTableEntity {}
        $State = Invoke-DeployHook
        $State.Current | Should -BeNullOrEmpty
        $State.ConfigError | Should -BeTrue
    }

    It 'is a config error when specific groups are chosen without group names' {
        $State = Invoke-DeployHook -App 'P_forms' -Groups ' , '
        $State.Current | Should -BeNullOrEmpty
        $State.ConfigError | Should -BeTrue
    }

    It 'grades a missing custom app as not deployed and carries the instance groups over the uploaded assignment' {
        Mock Get-CIPPAzDataTableEntity { New-TemplateRow $script:Custom }
        Mock Get-CIPPBaselineCacheRows { @([PSCustomObject]@{ titleId = 'P_other'; manifestId = 'x' }) }
        $State = Invoke-DeployHook
        $State.Expected.deployed | Should -BeTrue
        $State.Current.deployed | Should -BeFalse
        $State.Current.templateBody.displayName | Should -Be 'LOB'
        $State.Current.templateBody.assignment.type | Should -Be 'Groups'
        $State.Current.templateBody.assignment.groups | Should -Be @('Sales', 'Support')
    }

    It 'grades version <Have> against package 1.0.1 as <Graded>' -TestCases @(
        @{ Have = '1.0.0'; Graded = '1.0.0' }
        @{ Have = '1.0.1'; Graded = '1.0.1' }
        @{ Have = '2.0.0'; Graded = '1.0.1' }
    ) {
        Mock Get-CIPPAzDataTableEntity { New-TemplateRow $script:Custom }
        Mock Get-CIPPBaselineCacheRows { @([PSCustomObject]@{ titleId = 'T_1'; manifestId = 'm-1'; currentVersion = $Have; userAssignmentCategory = 'SpecificUsers' }) }
        $State = Invoke-DeployHook
        $State.Expected.version | Should -Be '1.0.1'
        $State.Current.version | Should -Be $Graded
        $State.Current.assignedTo | Should -Be 'SpecificUsers'
        $State.Expected.assignedTo | Should -Be 'SpecificUsers'
    }

    It 'grades a catalog app by titleId and expects Everyone for all users' {
        Mock Get-CIPPAzDataTableEntity { throw 'a catalog app must not read the template store' }
        Mock Get-CIPPBaselineCacheRows { @([PSCustomObject]@{ titleId = 'P_forms'; userAssignmentCategory = 'SpecificUsers' }) }
        $State = Invoke-DeployHook -App 'P_forms' -AssignTo 'allUsers' -Groups ''
        $State.Current.deployed | Should -BeTrue
        $State.Expected.assignedTo | Should -Be 'Everyone'
        $State.Current.assignedTo | Should -Be 'SpecificUsers'
        $State.Expected.PSObject.Properties['version'] | Should -BeNullOrEmpty
        $State.Current.templateBody.appKind | Should -Be 'Store'
        $State.Current.templateBody.store.titleId | Should -Be 'P_forms'
    }

    It 'grades an Outlook add-in manifest against the Exchange add-ins cache, at version <Have> as <Graded>' -TestCases @(
        @{ Have = '1.6.0'; Graded = '1.6.0' }
        @{ Have = '1.7.0'; Graded = '1.6.1' }
    ) {
        $script:Xml = @{ displayName = 'Signatures'; appKind = 'Custom'; custom = @{ manifestId = 'a-1'; version = '1.6.1'; manifestType = 'OfficeXml' }; assignment = @{ type = 'Everyone' } }
        Mock Get-CIPPAzDataTableEntity { New-TemplateRow $script:Xml }
        Mock Get-CIPPBaselineCacheRows { @([PSCustomObject]@{ appId = 'a-1'; appVersion = $Have; providedTo = 'SpecificUsers'; defaultStateForUser = 'Enabled' }) } -ParameterFilter { $Type -eq 'IntegratedAppsOutlook' }
        Mock Get-CIPPBaselineCacheRows { throw 'add-in manifests must not grade from the admin center cache' } -ParameterFilter { $Type -eq 'IntegratedApps' }
        $State = Invoke-DeployHook -AssignTo 'allUsers' -Groups ''
        $State.Expected.deployed | Should -BeTrue
        $State.Expected.assignedTo | Should -Be 'Everyone'
        $State.Current.deployed | Should -BeTrue
        $State.Current.assignedTo | Should -Be 'SpecificUsers'
        $State.Expected.alwaysOn | Should -BeTrue
        $State.Current.alwaysOn | Should -BeFalse
        $State.Current.version | Should -Be $Graded
        $State.Current.templateBody.custom.manifestType | Should -Be 'OfficeXml'
    }

    Context 'Outlook add-in manifest for groups' {
        BeforeEach {
            $script:Xml = @{ displayName = 'Signatures'; appKind = 'Custom'; custom = @{ manifestId = 'a-1'; version = '1.6.1'; manifestType = 'OfficeXml' }; assignment = @{ type = 'Everyone' } }
            Mock Get-CIPPAzDataTableEntity { New-TemplateRow $script:Xml }
            Mock Get-CIPPBaselineCacheRows { @([PSCustomObject]@{ appId = 'a-1'; appVersion = '1.6.1'; providedTo = 'SpecificUsers'; userList = @('U1') }) } -ParameterFilter { $Type -eq 'IntegratedAppsOutlook' }
            Mock Get-CIPPBaselineCacheRows {
                @(
                    [PSCustomObject]@{ ExternalDirectoryObjectId = 'u1'; recipientTypeDetails = 'UserMailbox'; UPN = 'adele@contoso.com' }
                    [PSCustomObject]@{ ExternalDirectoryObjectId = 'u2'; recipientTypeDetails = 'UserMailbox'; UPN = 'ben@contoso.com' }
                    [PSCustomObject]@{ ExternalDirectoryObjectId = 's1'; recipientTypeDetails = 'SharedMailbox'; UPN = 'info@contoso.com' }
                )
            } -ParameterFilter { $Type -eq 'Mailboxes' }
            Mock Get-CIPPBaselineCacheRows {
                @(
                    [PSCustomObject]@{ id = 'g1'; displayName = 'Sales'; members = @(@{ id = 'u1' }, @{ id = 's1' }) }
                    [PSCustomObject]@{ id = 'g2'; displayName = 'Support'; members = @(@{ id = 'u2' }, @{ id = 'g9' }) }
                )
            } -ParameterFilter { $Type -eq 'Groups' }
        }

        It 'grades the exact people: the groups'' members with their own mailbox, by UPN' {
            $State = Invoke-DeployHook
            $State.Expected.assignedTo | Should -Be 'SpecificUsers'
            $State.Expected.users | Should -Be 'adele@contoso.com, ben@contoso.com'
            $State.Current.users | Should -Be 'adele@contoso.com'
            $State.Current.templateBody.assignment.type | Should -Be 'Groups'
        }

        It 'is a config error when a group is not in the groups cache' {
            $State = Invoke-DeployHook -Groups 'Sales, Finance'
            $State.Current | Should -BeNullOrEmpty
            $State.ConfigError | Should -BeTrue
            $State.NoDataReason | Should -BeLike "*'Finance' was not found*"
        }
    }

    It 'executor hands the carried app to the shared deploy helper and throws without one' {
        Mock Invoke-CIPPIntegratedAppTemplate { 'Deployed LOB' }
        Mock Write-LogMessage {}
        Invoke-CIPPBaselineIntegratedAppDeploy -Remediate @{} -TenantFilter $script:Tenant -Current ([PSCustomObject]@{ templateBody = [PSCustomObject]$script:Custom })
        Should -Invoke Invoke-CIPPIntegratedAppTemplate -ParameterFilter { $TenantFilter -eq $script:Tenant -and $Template.displayName -eq 'LOB' -and $null -eq $DeployedApps } -Times 1 -Exactly
        { Invoke-CIPPBaselineIntegratedAppDeploy -Remediate @{} -TenantFilter $script:Tenant -Current $null } | Should -Throw
    }
}

Describe 'IntegratedAppsBlocked' {
    BeforeEach {
        Mock Test-CIPPBaselineCacheCollected { $true }
        Mock Get-CIPPBaselineCacheRows { @([PSCustomObject]@{ titleId = 'P_zoom' }) }
        $script:Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ blockedApps = @([PSCustomObject]@{ value = 'P_zoom'; label = 'Zoom' }, [PSCustomObject]@{ value = 'P_box'; label = 'Box' }) } }
    }

    It 'lists the selected apps that are not blocked' {
        $State = Get-CIPPBaselineIntegratedAppsBlockedState -Item $script:Item -TenantFilter $script:Tenant
        @($State.Current.notBlocked) | Should -Be @('Box')
        @($State.Current.missingApps.titleId) | Should -Be @('P_box')
        @($State.Expected.notBlocked).Count | Should -Be 0
        Should -Invoke Get-CIPPBaselineCacheRows -ParameterFilter { $Type -eq 'IntegratedAppsBlocked' -and $CollectorType -eq 'IntegratedApps' } -Times 1 -Exactly
    }

    It 'is No Data when the blocked cache was never collected' {
        Mock Get-CIPPBaselineCacheRows { @() }
        Mock Test-CIPPBaselineCacheCollected { $false }
        (Get-CIPPBaselineIntegratedAppsBlockedState -Item $script:Item -TenantFilter $script:Tenant).Current | Should -BeNullOrEmpty
    }

    It 'executor blocks each missing app from its catalog entry and keeps going past a failure' {
        Mock New-GraphGetRequest { [PSCustomObject]@{ appDetail = [PSCustomObject]@{ titleId = ($uri -replace '.*/availableApps/([^?]+).*', '$1') } } }
        Mock Set-CIPPIntegratedApp { if ($App.titleId -eq 'P_a') { throw 'boom' } }
        Mock Write-LogMessage {}
        $Current = [PSCustomObject]@{ missingApps = @([PSCustomObject]@{ titleId = 'P_a'; title = 'A' }, [PSCustomObject]@{ titleId = 'P_b'; title = 'B' }) }
        { Invoke-CIPPBaselineIntegratedAppsBlocked -Remediate @{} -TenantFilter $script:Tenant -Current $Current } | Should -Not -Throw
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'BLOCK' } -Times 2 -Exactly
        Mock Set-CIPPIntegratedApp { throw 'boom' }
        { Invoke-CIPPBaselineIntegratedAppsBlocked -Remediate @{} -TenantFilter $script:Tenant -Current $Current } | Should -Throw '*Could not block any*'
    }
}

Describe 'IntegratedAppsOrgSettings' {
    BeforeEach {
        Mock Get-CIPPBaselineCacheRows { @([PSCustomObject]@{ id = 'settings'; areFirstPartyAppsAllowed = $true; areThirdPartyAppsAllowed = $true; areMicrosoftCertified3PAppsAllowed = $false; areLOBAppsAllowed = $true }) }
    }

    It 'uses Microsoft defaults for unsaved switches and is compliant on a default tenant' {
        $State = Get-CIPPBaselineIntegratedAppsOrgSettingsState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter $script:Tenant
        $State.Expected.areLOBAppsAllowed | Should -BeTrue
        $State.Expected.areMicrosoftCertified3PAppsAllowed | Should -BeFalse
        $State.Current.changes.Count | Should -Be 0
    }

    It 'carries only the settings that differ' {
        $Vars = [PSCustomObject]@{ allowThirdPartyApps = $false; allowCustomApps = 'false'; allowFirstPartyApps = $true }
        $State = Get-CIPPBaselineIntegratedAppsOrgSettingsState -Item ([PSCustomObject]@{ Variables = $Vars }) -TenantFilter $script:Tenant
        @($State.Current.changes.Keys) | Should -Be @('areThirdPartyAppsAllowed', 'areLOBAppsAllowed')
        $State.Current.changes['areLOBAppsAllowed'] | Should -BeFalse
    }

    It 'is No Data when the settings row is missing' {
        Mock Get-CIPPBaselineCacheRows { @() }
        (Get-CIPPBaselineIntegratedAppsOrgSettingsState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter $script:Tenant).Current | Should -BeNullOrEmpty
    }

    It 'executor PATCHes workloadSettings with only the changes' {
        Mock New-GraphPOSTRequest { [PSCustomObject]@{ statusCode = 'Success' } }
        Mock Write-LogMessage {}
        $Changes = [ordered]@{ areLOBAppsAllowed = $false }
        Invoke-CIPPBaselineIntegratedAppsOrgSettings -Remediate @{} -TenantFilter $script:Tenant -Current ([PSCustomObject]@{ changes = $Changes })
        Should -Invoke New-GraphPOSTRequest -ParameterFilter {
            $type -eq 'PATCH' -and $uri -eq 'https://admin.microsoft.com/fd/addins/api/v2/settings' -and $scope -eq 'https://admin.microsoft.com/.default' -and $body -eq '{"workloadSettings":{"areLOBAppsAllowed":false}}'
        } -Times 1 -Exactly
    }
}
