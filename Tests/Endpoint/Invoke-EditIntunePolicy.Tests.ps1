BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function New-GraphPOSTRequest { param($uri, $tenantid, $type, $body, $asapp) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntunePolicyListDefinitions.ps1')

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/MEM/Invoke-EditIntunePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function New-Request ([hashtable]$Extra = @{}) {
        $Body = @{ tenantFilter = 'contoso.onmicrosoft.com'; ID = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; policyType = 'deviceConfigurations'; newDisplayName = 'New name' }
        foreach ($Key in $Extra.Keys) { $Body[$Key] = $Extra[$Key] }
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'EditIntunePolicy' }; Headers = @{}; Body = [pscustomobject]$Body }
    }
}

Describe 'Invoke-EditIntunePolicy' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock New-GraphPOSTRequest {}
    }

    It 'sends the <PolicyType> rename from <Page> to <Expected>' -ForEach @(
        @{ Page = 'Configuration Policies'; PolicyType = 'DeviceConfigurations'; Expected = 'deviceManagement/DeviceConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'WindowsDriverUpdateProfiles'; Expected = 'deviceManagement/WindowsDriverUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'WindowsFeatureUpdateProfiles'; Expected = 'deviceManagement/WindowsFeatureUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'windowsQualityUpdatePolicies'; Expected = 'deviceManagement/windowsQualityUpdatePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'windowsQualityUpdateProfiles'; Expected = 'deviceManagement/windowsQualityUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'hardwareConfigurations'; Expected = 'deviceManagement/hardwareConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'GroupPolicyConfigurations'; Expected = 'deviceManagement/GroupPolicyConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'ConfigurationPolicies'; Expected = 'deviceManagement/ConfigurationPolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'name' }
        @{ Page = 'Compliance Policies'; PolicyType = 'deviceCompliancePolicies'; Expected = 'deviceManagement/deviceCompliancePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'Intents'; Expected = 'deviceManagement/Intents'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'MobileAppConfigurations'; Expected = 'deviceAppManagement/MobileAppConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'App Protection'; PolicyType = 'mobileAppConfigurations'; Expected = 'deviceAppManagement/mobileAppConfigurations'; Id = 'A_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; PlatformType = 'deviceAppManagement'; NameProperty = 'displayName' }
        @{ Page = 'Configuration Policies'; PolicyType = 'ManagedAppPolicies'; Expected = 'deviceAppManagement/ManagedAppPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; NameProperty = 'displayName' }
        @{ Page = 'App Protection'; PolicyType = 'androidManagedAppProtection'; Expected = 'deviceAppManagement/androidManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; PlatformType = 'deviceAppManagement'; NameProperty = 'displayName' }
        @{ Page = 'App Protection'; PolicyType = 'iosManagedAppProtection'; Expected = 'deviceAppManagement/iosManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; PlatformType = 'deviceAppManagement'; NameProperty = 'displayName' }
        @{ Page = 'App Protection'; PolicyType = 'windowsManagedAppProtection'; Expected = 'deviceAppManagement/windowsManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; PlatformType = 'deviceAppManagement'; NameProperty = 'displayName' }
        @{ Page = 'App Protection'; PolicyType = 'mdmWindowsInformationProtectionPolicy'; Expected = 'deviceAppManagement/mdmWindowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; PlatformType = 'deviceAppManagement'; NameProperty = 'displayName' }
        @{ Page = 'the existing type switch'; PolicyType = 'windowsInformationProtectionPolicy'; Expected = 'deviceAppManagement/windowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; PlatformType = 'deviceAppManagement'; NameProperty = 'displayName' }
        @{ Page = 'App Protection'; PolicyType = 'targetedManagedAppConfiguration'; Expected = 'deviceAppManagement/targetedManagedAppConfigurations'; Id = 'A_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; PlatformType = 'deviceAppManagement'; NameProperty = 'displayName' }
    ) {
        $Sent = @{ policyType = $PolicyType; ID = $Id; description = 'New description' }
        if ($PlatformType) { $Sent.platformType = $PlatformType }
        $Response = Invoke-EditIntunePolicy -Request (New-Request $Sent)
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $Patch = $body | ConvertFrom-Json -AsHashtable
            $uri -ceq "https://graph.microsoft.com/beta/$Expected/$Id" -and
            $tenantid -ceq 'contoso.onmicrosoft.com' -and
            $type -eq 'PATCH' -and
            $asapp -eq $true -and
            (@($Patch.Keys | Sort-Object) -join ',') -ceq (@('description', $NameProperty | Sort-Object) -join ',') -and
            $Patch[$NameProperty] -ceq 'New name' -and
            $Patch.description -ceq 'New description'
        }
    }

    It 'accepts every policy family the policy list returns' {
        $Refused = foreach ($Definition in Get-CIPPIntunePolicyListDefinitions) {
            $Response = Invoke-EditIntunePolicy -Request (New-Request @{ policyType = $Definition.Id })
            if ($Response.StatusCode -ne 200) { $Definition.Id }
        }
        $Refused | Should -BeNullOrEmpty
    }

    It 'takes the platform from the policy type, not from platformType (<PolicyType>)' -ForEach @(
        @{ PolicyType = 'deviceConfigurations'; PlatformType = 'deviceAppManagement'; Expected = 'deviceManagement/deviceConfigurations' }
        @{ PolicyType = 'iosManagedAppProtection'; PlatformType = 'deviceManagement'; Expected = 'deviceAppManagement/iosManagedAppProtections' }
        @{ PolicyType = 'intents'; PlatformType = 'identity'; Expected = 'deviceManagement/intents' }
    ) {
        $Response = Invoke-EditIntunePolicy -Request (New-Request @{ policyType = $PolicyType; platformType = $PlatformType })
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $uri -ceq "https://graph.microsoft.com/beta/$Expected/0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b"
        }
    }

    It 'returns 400 without calling Graph when <Case>' -ForEach @(
        @{ Case = 'policyType is missing'; Body = @{ policyType = $null } }
        @{ Case = 'policyType is not an Intune policy collection'; Body = @{ policyType = 'managedDevices' } }
        @{ Case = 'policyType carries a path'; Body = @{ policyType = 'conditionalAccess/policies'; platformType = 'identity' } }
        @{ Case = 'policyType starts with another platform'; Body = @{ policyType = 'identity/conditionalAccess/policies' } }
        @{ Case = 'policyType is a known type followed by a path'; Body = @{ policyType = 'deviceConfigurations/0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b/assignments' } }
        @{ Case = 'platformType names another platform'; Body = @{ policyType = 'namedLocations'; platformType = 'identity/conditionalAccess' } }
        @{ Case = 'policyType is a directory collection'; Body = @{ policyType = 'administrativeUnits'; platformType = 'directory' } }
        @{ Case = 'policyType is a role collection'; Body = @{ policyType = 'roleDefinitions'; platformType = 'roleManagement/directory' } }
        @{ Case = 'policyType is an authentication collection'; Body = @{ policyType = 'authenticationStrengthPolicies'; platformType = 'policies' } }
        @{ Case = 'policyType is an object id'; Body = @{ policyType = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; platformType = 'users' } }
        @{ Case = 'policyType is a list'; Body = @{ policyType = @('deviceConfigurations', 'intents') } }
        @{ Case = 'ID is missing'; Body = @{ ID = $null } }
        @{ Case = 'ID is empty'; Body = @{ ID = '' } }
        @{ Case = 'ID carries a path'; Body = @{ ID = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b/assign' } }
        @{ Case = 'ID carries a query'; Body = @{ ID = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b?$select=id' } }
        @{ Case = 'ID carries a bracket'; Body = @{ ID = "0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b('x')" } }
        @{ Case = 'ID carries a colon'; Body = @{ ID = 'T_0f1e2d3c:x' } }
        @{ Case = 'ID carries a dot segment'; Body = @{ ID = '..' } }
        @{ Case = 'ID carries a space'; Body = @{ ID = 'T_0f1e2d3c x' } }
        @{ Case = 'ID ends in a newline'; Body = @{ ID = "0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b`n" } }
        @{ Case = 'ID is a list'; Body = @{ ID = @('T_0f1e2d3c', 'A_0f1e2d3c') } }
        @{ Case = 'ID holds a letter outside A to Z'; Body = @{ ID = "T_0f1e2d3c$([char]0x212A)" } }
        @{ Case = 'tenantFilter is missing'; Body = @{ tenantFilter = $null } }
        @{ Case = 'tenantFilter is empty'; Body = @{ tenantFilter = '' } }
    ) {
        $Response = Invoke-EditIntunePolicy -Request (New-Request $Body)
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -Not -BeNullOrEmpty
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'returns 500 when Graph refuses the update' {
        Mock New-GraphPOSTRequest { throw 'Graph refused the request' }
        $Response = Invoke-EditIntunePolicy -Request (New-Request)
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed to update Intune policy*Graph refused the request'
    }
}
