# Pester tests for Invoke-ExecAssignPolicy assignment mode defaults.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecAssignPolicy.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName

    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Set-CIPPAssignedPolicy { param($PolicyId, $TenantFilter, $GroupName, $GroupNames, $GroupIds, $Type, $Headers, $AssignmentMode) }
    function New-GraphGetRequest { param($uri, $tenantid) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')

    . $FunctionPath
}

Describe 'Invoke-ExecAssignPolicy assignment mode' {
    BeforeEach {
        $script:assignmentMode = $null
        Mock -CommandName Set-CIPPAssignedPolicy -MockWith {
            $script:assignmentMode = $AssignmentMode
        }
    }

    It 'defaults omitted assignment mode to append' {
        $request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ExecAssignPolicy' }
            Headers = @{}
            Body    = [pscustomobject]@{
                tenantFilter = 'contoso.onmicrosoft.com'
                ID           = 'policy-1'
                Type         = 'configurationPolicies'
                AssignTo     = 'AllDevices'
            }
        }

        $response = Invoke-ExecAssignPolicy -Request $request -TriggerMetadata $null

        $response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $script:assignmentMode | Should -Be 'append'
    }

    It 'preserves explicit replace mode' {
        $request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ExecAssignPolicy' }
            Headers = @{}
            Body    = [pscustomobject]@{
                tenantFilter  = 'contoso.onmicrosoft.com'
                ID            = 'policy-1'
                Type          = 'configurationPolicies'
                AssignTo      = 'AllDevices'
                assignmentMode = 'replace'
            }
        }

        $null = Invoke-ExecAssignPolicy -Request $request -TriggerMetadata $null

        $script:assignmentMode | Should -Be 'replace'
    }
}

Describe 'Invoke-ExecAssignPolicy group names' {
    BeforeAll {
        function New-NamesRequest($Names) {
            [pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'ExecAssignPolicy' }
                Headers = @{}
                Body    = [pscustomobject]@{ tenantFilter = 'contoso.onmicrosoft.com'; ID = 'policy-1'; Type = 'configurationPolicies'; GroupNames = $Names }
            }
        }
    }
    BeforeEach {
        Mock -CommandName Set-CIPPAssignedPolicy -MockWith { 'Assigned' }
        Mock -CommandName New-GraphGetRequest -MockWith {
            @(
                [pscustomobject]@{ id = 'g-sales'; displayName = 'Sales' }
                [pscustomobject]@{ id = 'g-finance'; displayName = 'Finance' }
                [pscustomobject]@{ id = 'g-alldevices'; displayName = 'AllDevices' }
                [pscustomobject]@{ id = 'g-dup1'; displayName = 'Twice' }
                [pscustomobject]@{ id = 'g-dup2'; displayName = 'Twice' }
            )
        }
    }

    It 'resolves GroupNames alone to group ids' {
        $response = Invoke-ExecAssignPolicy -Request (New-NamesRequest @('Sales', 'Finance')) -TriggerMetadata $null

        $response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Set-CIPPAssignedPolicy -Times 1 -Exactly -ParameterFilter { (@($GroupIds) -join ',') -eq 'g-sales,g-finance' -and -not $GroupName }
    }

    It 'assigns a group named <Name> to that group, not tenant-wide' -ForEach @(@{ Name = 'AllDevices' }) {
        $null = Invoke-ExecAssignPolicy -Request (New-NamesRequest @($Name)) -TriggerMetadata $null

        Should -Invoke Set-CIPPAssignedPolicy -Times 1 -Exactly -ParameterFilter { (@($GroupIds) -join ',') -eq 'g-alldevices' -and -not $GroupName }
    }

    It 'refuses a name that matches <Expected>' -ForEach @(
        @{ Name = 'Missing'; Expected = 'no group'; Status = [System.Net.HttpStatusCode]::NotFound }
        @{ Name = 'Twice'; Expected = 'several groups'; Status = [System.Net.HttpStatusCode]::BadRequest }
    ) {
        $response = Invoke-ExecAssignPolicy -Request (New-NamesRequest @($Name)) -TriggerMetadata $null

        $response.StatusCode | Should -Be $Status
        $response.Body.Results | Should -BeLike "*Group*'$Name'*Policy not assigned*"
        Should -Invoke Set-CIPPAssignedPolicy -Times 0 -Exactly
    }
}

Describe 'Invoke-ExecAssignPolicy accepted policy types' {
    BeforeAll {
        function New-GraphPOSTRequest { param($uri, $tenantid, $type, $body) }
        function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
        function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntunePolicyListDefinitions.ps1')
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Set-CIPPAssignedPolicy.ps1')

        function New-AssignRequest ([hashtable]$Extra = @{}) {
            $Body = @{
                tenantFilter        = 'contoso.onmicrosoft.com'
                ID                  = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'
                type                = 'deviceConfigurations'
                GroupIds            = @('11111111-1111-4111-8111-111111111111')
                GroupNames          = @('Sales')
                ExcludeGroupIds     = @()
                ExcludeGroupNames   = @()
                assignmentDirection = 'include'
                assignmentMode      = 'append'
            }
            foreach ($Key in $Extra.Keys) { $Body[$Key] = $Extra[$Key] }
            [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecAssignPolicy' }; Headers = @{}; Body = [pscustomobject]$Body }
        }
    }
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith {}
        Mock -CommandName New-GraphGetRequest -MockWith { @() }
        Mock -CommandName New-GraphPOSTRequest -MockWith {}
    }

    It 'assigns the <Type> policy from <Source> at <Expected>' -ForEach @(
        @{ Source = 'Configuration Policies'; Type = 'DeviceConfigurations'; Expected = 'deviceManagement/DeviceConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'WindowsDriverUpdateProfiles'; Expected = 'deviceManagement/WindowsDriverUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'WindowsFeatureUpdateProfiles'; Expected = 'deviceManagement/WindowsFeatureUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'windowsQualityUpdatePolicies'; Expected = 'deviceManagement/windowsQualityUpdatePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'windowsQualityUpdateProfiles'; Expected = 'deviceManagement/windowsQualityUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'hardwareConfigurations'; Expected = 'deviceManagement/hardwareConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'GroupPolicyConfigurations'; Expected = 'deviceManagement/GroupPolicyConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'MobileAppConfigurations'; Expected = 'deviceManagement/MobileAppConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'ConfigurationPolicies'; Expected = 'deviceManagement/ConfigurationPolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'deviceCompliancePolicies'; Expected = 'deviceManagement/deviceCompliancePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'Intents'; Expected = 'deviceManagement/Intents'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Configuration Policies'; Type = 'ManagedAppPolicies'; Expected = 'deviceManagement/ManagedAppPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Compliance Policies'; Type = 'deviceCompliancePolicies'; Expected = 'deviceManagement/deviceCompliancePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'App Protection'; Type = 'androidManagedAppProtection'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/androidManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'App Protection'; Type = 'iosManagedAppProtection'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/iosManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'App Protection'; Type = 'windowsManagedAppProtection'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/windowsManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'App Protection'; Type = 'mdmWindowsInformationProtectionPolicy'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/mdmWindowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'App Protection'; Type = 'targetedManagedAppConfiguration'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/targetedManagedAppConfigurations'; Id = 'A_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'App Protection'; Type = 'mobileAppConfigurations'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/mobileAppConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Scripts'; Type = 'deviceManagementScripts'; Expected = 'deviceManagement/deviceManagementScripts'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Scripts'; Type = 'deviceShellScripts'; Expected = 'deviceManagement/deviceShellScripts'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Scripts'; Type = 'deviceHealthScripts'; Expected = 'deviceManagement/deviceHealthScripts'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'Scripts'; Type = 'configurationPolicies'; Expected = 'deviceManagement/configurationPolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the enrollment restriction deploy'; Type = 'deviceEnrollmentConfigurations'; Expected = 'deviceManagement/deviceEnrollmentConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b_SinglePlatformRestriction' }
        @{ Source = 'the template deploy'; Type = 'deviceConfigurations'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/deviceConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'configurationPolicies'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/configurationPolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'groupPolicyConfigurations'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/groupPolicyConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'deviceCompliancePolicies'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/deviceCompliancePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'windowsDriverUpdateProfiles'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/windowsDriverUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'windowsFeatureUpdateProfiles'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/windowsFeatureUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'windowsQualityUpdatePolicies'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/windowsQualityUpdatePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'windowsQualityUpdateProfiles'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/windowsQualityUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'hardwareConfigurations'; PlatformType = 'deviceManagement'; Expected = 'deviceManagement/hardwareConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'mobileAppConfigurations'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/mobileAppConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'androidManagedAppProtections'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/androidManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'iosManagedAppProtections'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/iosManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'windowsManagedAppProtections'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/windowsManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'defaultManagedAppProtections'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/defaultManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'targetedManagedAppConfigurations'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/targetedManagedAppConfigurations'; Id = 'A_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'windowsInformationProtectionPolicies'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/windowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the template deploy'; Type = 'mdmWindowsInformationProtectionPolicies'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/mdmWindowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Source = 'the type mapping'; Type = 'windowsInformationProtectionPolicy'; PlatformType = 'deviceAppManagement'; Expected = 'deviceAppManagement/windowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
    ) {
        $Sent = @{ type = $Type; ID = $Id }
        if ($PlatformType) { $Sent.platformType = $PlatformType }
        $Response = Invoke-ExecAssignPolicy -Request (New-AssignRequest $Sent) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -ceq "https://graph.microsoft.com/beta/$Expected('$Id')/assignments" -and $tenantid -ceq 'contoso.onmicrosoft.com'
        }
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $uri -ceq "https://graph.microsoft.com/beta/$Expected('$Id')/assign" -and $tenantid -ceq 'contoso.onmicrosoft.com' -and $type -eq 'POST'
        }
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly
    }

    It 'accepts every policy family the policy list returns' {
        $Refused = foreach ($Definition in Get-CIPPIntunePolicyListDefinitions) {
            $Response = Invoke-ExecAssignPolicy -Request (New-AssignRequest @{ type = $Definition.Id }) -TriggerMetadata $null
            if ($Response.StatusCode -ne 200) { $Definition.Id }
        }
        $Refused | Should -BeNullOrEmpty
    }

    It 'returns 400 without calling Graph when <Case>' -ForEach @(
        @{ Case = 'Type is missing'; Body = @{ type = $null } }
        @{ Case = 'Type is the device collection'; Body = @{ type = 'managedDevices'; ID = 'de000001-0000-4000-8000-0000000000de' } }
        @{ Case = 'Type is an object'; Body = @{ type = [pscustomobject]@{ a = 'deviceConfigurations' } } }
        @{ Case = 'Type carries an object id and an action'; Body = @{ type = "managedDevices('de000001-0000-4000-8000-0000000000de')/remoteLock?x=" } }
        @{ Case = 'Type is the Autopilot profile collection'; Body = @{ type = 'windowsAutopilotDeploymentProfiles' } }
        @{ Case = 'Type is the role collection'; Body = @{ type = 'roleDefinitions' } }
        @{ Case = 'Type is a known type followed by a path'; Body = @{ type = 'deviceConfigurations/0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b/assignments' } }
        @{ Case = 'Type is a known type followed by a query'; Body = @{ type = 'deviceConfigurations?x=' } }
        @{ Case = 'Type is a known type with a character that is not shown'; Body = @{ type = "deviceConfigurations$([char]0x200B)" } }
        @{ Case = 'Type is a list'; Body = @{ type = @('deviceConfigurations', 'intents') } }
        @{ Case = 'platformType names another platform'; Body = @{ platformType = 'identity' } }
        @{ Case = 'platformType carries a path'; Body = @{ platformType = 'deviceManagement/managedDevices' } }
        @{ Case = 'platformType is a known platform with a character that is not shown'; Body = @{ platformType = "deviceManagement$([char]0x200B)" } }
        @{ Case = 'platformType is a list'; Body = @{ platformType = @('deviceManagement', 'deviceAppManagement') } }
        @{ Case = 'ID is missing'; Body = @{ ID = $null } }
        @{ Case = 'ID is empty'; Body = @{ ID = '' } }
        @{ Case = 'ID carries a path'; Body = @{ ID = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b/assign' } }
        @{ Case = 'ID carries a bracket and a query'; Body = @{ ID = "x')/remoteLock?a=('" } }
        @{ Case = 'ID carries a space'; Body = @{ ID = 'T_0f1e2d3c x' } }
        @{ Case = 'ID ends in a newline'; Body = @{ ID = "0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b`n" } }
        @{ Case = 'ID is a list'; Body = @{ ID = @('T_0f1e2d3c', 'A_0f1e2d3c') } }
        @{ Case = 'ID holds a letter outside A to Z'; Body = @{ ID = "T_0f1e2d3c$([char]0x212A)" } }
        @{ Case = 'tenantFilter is missing'; Body = @{ tenantFilter = $null } }
        @{ Case = 'tenantFilter is empty'; Body = @{ tenantFilter = '' } }
    ) {
        $Response = Invoke-ExecAssignPolicy -Request (New-AssignRequest $Body) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -Not -BeNullOrEmpty
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }
}
