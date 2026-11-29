# Pester tests for the AppProtection branch of Get-CIPPIntunePolicy: the lookup must read every
# collection AppProtection templates deploy to, or the standard reports a deployed policy as missing.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function New-GraphBulkRequest { [CmdletBinding()] param($Requests, $tenantid, $NoAuthCheck, $scope, $asapp) }
    function Write-LogMessage { [CmdletBinding()] param($message, $tenant, $API, $tenantId, $headers, $user, $sev, $Sev2, $LogData) }
    function Get-CippException { [CmdletBinding()] param($Exception) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntunePolicy.ps1')
}

Describe 'Get-CIPPIntunePolicy -TemplateType AppProtection' {
    BeforeEach {
        Mock -CommandName New-GraphBulkRequest -MockWith {
            @(
                [PSCustomObject]@{ id = 'androidManagedAppProtections'; body = [PSCustomObject]@{ value = @() } }
                [PSCustomObject]@{ id = 'iosManagedAppProtections'; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'T_ios'; displayName = 'iOS APP' }) } }
                [PSCustomObject]@{ id = 'windowsManagedAppProtections'; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'W_win'; displayName = 'Edge for Business' }) } }
                [PSCustomObject]@{ id = 'targetedManagedAppConfigurations'; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'A_cfg'; displayName = 'Outlook - Focused Inbox' }) } }
            )
        }
    }

    It 'finds a <Type> by <By>' -ForEach @(
        @{ Type = 'managed app configuration'; By = 'display name'; Params = @{ DisplayName = 'Outlook - Focused Inbox' }; Id = 'A_cfg'; ODataType = '#microsoft.graph.targetedManagedAppConfiguration' }
        @{ Type = 'managed app configuration'; By = 'id'; Params = @{ PolicyId = 'A_cfg' }; Id = 'A_cfg'; ODataType = '#microsoft.graph.targetedManagedAppConfiguration' }
        @{ Type = 'Windows app protection policy'; By = 'display name'; Params = @{ DisplayName = 'Edge for Business' }; Id = 'W_win'; ODataType = '#microsoft.graph.windowsManagedAppProtection' }
        @{ Type = 'Windows app protection policy'; By = 'id'; Params = @{ PolicyId = 'W_win' }; Id = 'W_win'; ODataType = '#microsoft.graph.windowsManagedAppProtection' }
    ) {
        $Policy = Get-CIPPIntunePolicy -TemplateType 'AppProtection' -tenantFilter 'contoso.onmicrosoft.com' @Params

        $Policy.id | Should -Be $Id
        $Policy.'@odata.type' | Should -Be $ODataType
        $Policy.cippconfiguration | Should -Not -BeNullOrEmpty
    }

    It 'expands target apps on every collection it reads' {
        $null = Get-CIPPIntunePolicy -TemplateType 'AppProtection' -tenantFilter 'contoso.onmicrosoft.com' -PolicyId 'T_ios'

        Should -Invoke New-GraphBulkRequest -Times 1 -Exactly -ParameterFilter {
            ($Requests.url -join ',') -eq (@('android', 'ios', 'windows').ForEach({ "deviceAppManagement/$($_)ManagedAppProtections?`$expand=apps" }) + 'deviceAppManagement/targetedManagedAppConfigurations?$expand=apps' -join ',')
        }
    }

    It 'returns nothing for an unknown name' {
        Get-CIPPIntunePolicy -TemplateType 'AppProtection' -tenantFilter 'contoso.onmicrosoft.com' -DisplayName 'missing' | Should -BeNullOrEmpty
    }

    It 'lists every app protection and managed app configuration policy' {
        $All = @(Get-CIPPIntunePolicy -TemplateType 'AppProtection' -tenantFilter 'contoso.onmicrosoft.com')

        @($All.id) | Should -Be @('T_ios', 'W_win', 'A_cfg')
    }
}
