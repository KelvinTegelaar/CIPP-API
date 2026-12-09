# Pester tests for Invoke-RemovePolicy Graph URL construction (issue #6384).

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-RemovePolicy.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName

    # The URLName -> Graph segment mapping lives in its own function and is exactly what the
    # assertions below check, so load the real one rather than stubbing it.
    $GraphPathPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CIPPIntunePolicyGraphPath.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName

    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function New-GraphPostRequest { param($uri, $type, $tenant) }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant, $LogData) }
    function Get-CippException { param($Exception) }

    . $GraphPathPath
    . $FunctionPath
}

Describe 'Invoke-RemovePolicy Graph URL' {
    BeforeEach {
        $script:deleteUri = $null
        Mock -CommandName New-GraphPostRequest -MockWith {
            $script:deleteUri = $uri
        }
        Mock -CommandName Write-LogMessage -MockWith {}
    }

    It 'maps singular app protection URLNames to the plural deviceAppManagement segment' {
        $request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'RemovePolicy' }
            Headers = @{}
            Query   = [pscustomobject]@{
                tenantFilter = 'contoso.onmicrosoft.com'
                ID           = 'T_policy-1'
                URLName      = 'androidManagedAppProtection'
            }
            Body    = [pscustomobject]@{}
        }

        $response = Invoke-RemovePolicy -Request $request -TriggerMetadata $null

        $response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $script:deleteUri | Should -Be "https://graph.microsoft.com/beta/deviceAppManagement/androidManagedAppProtections('T_policy-1')"
    }

    It 'keeps mobileAppConfigurations under deviceAppManagement' {
        $request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'RemovePolicy' }
            Headers = @{}
            Query   = [pscustomobject]@{
                tenantFilter = 'contoso.onmicrosoft.com'
                ID           = 'config-1'
                URLName      = 'mobileAppConfigurations'
            }
            Body    = [pscustomobject]@{}
        }

        $null = Invoke-RemovePolicy -Request $request -TriggerMetadata $null

        $script:deleteUri | Should -Be "https://graph.microsoft.com/beta/deviceAppManagement/mobileAppConfigurations('config-1')"
    }

    It 'defaults other URLNames to deviceManagement' {
        $request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'RemovePolicy' }
            Headers = @{}
            Query   = [pscustomobject]@{
                tenantFilter = 'contoso.onmicrosoft.com'
                ID           = 'policy-2'
                URLName      = 'deviceConfigurations'
            }
            Body    = [pscustomobject]@{}
        }

        $null = Invoke-RemovePolicy -Request $request -TriggerMetadata $null

        $script:deleteUri | Should -Be "https://graph.microsoft.com/beta/deviceManagement/deviceConfigurations('policy-2')"
    }

    It 'reports a raised multi-admin approval as pending, not failed' {
        Mock -CommandName New-GraphPostRequest -MockWith {
            $Exception = [System.Exception]::new('Approval request abc has been raised')
            $Exception.Data['IntuneApprovalCode'] = 'abc'
            throw $Exception
        }
        $request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'RemovePolicy' }
            Headers = @{}
            Query   = [pscustomobject]@{
                tenantFilter = 'contoso.onmicrosoft.com'
                ID           = 'policy-3'
                URLName      = 'configurationPolicies'
            }
            Body    = [pscustomobject]@{}
        }

        $response = Invoke-RemovePolicy -Request $request -TriggerMetadata $null

        $response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Accepted)
        $response.Body.Results.state | Should -Be 'warning'
        $response.Body.Results.copyField | Should -Be 'abc'
        $response.Body.Results.resultText | Should -Match 'not deleted yet. Approval request abc has been raised'
    }

    It 'reports a delete whose approval request is already open as pending' {
        Mock -CommandName New-GraphPostRequest -MockWith {
            throw '{"Message": "An active Approval Request already exists for this entity"}'
        }
        $request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'RemovePolicy' }
            Headers = @{}
            Query   = [pscustomobject]@{
                tenantFilter = 'contoso.onmicrosoft.com'
                ID           = 'policy-4'
                URLName      = 'configurationPolicies'
            }
            Body    = [pscustomobject]@{}
        }

        $response = Invoke-RemovePolicy -Request $request -TriggerMetadata $null

        $response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Accepted)
        $response.Body.Results.state | Should -Be 'warning'
        $response.Body.Results.resultText | Should -Match 'already waiting'
    }
}

Describe 'Invoke-RemovePolicy accepted policy types' {
    BeforeAll {
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntunePolicyListDefinitions.ps1')

        function New-RemoveRequest ([hashtable]$Extra = @{}) {
            $Body = @{ tenantFilter = 'contoso.onmicrosoft.com'; ID = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b'; URLName = 'deviceConfigurations' }
            foreach ($Key in $Extra.Keys) { $Body[$Key] = $Extra[$Key] }
            [pscustomobject]@{ Params = @{ CIPPEndpoint = 'RemovePolicy' }; Headers = @{}; Query = [pscustomobject]@{}; Body = [pscustomobject]$Body }
        }
    }
    BeforeEach {
        Mock -CommandName New-GraphPostRequest -MockWith {}
        Mock -CommandName Write-LogMessage -MockWith {}
    }

    It 'deletes the <UrlName> policy from <Page> at <Expected>' -ForEach @(
        @{ Page = 'Configuration Policies'; UrlName = 'DeviceConfigurations'; Expected = 'deviceManagement/DeviceConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'WindowsDriverUpdateProfiles'; Expected = 'deviceManagement/WindowsDriverUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'WindowsFeatureUpdateProfiles'; Expected = 'deviceManagement/WindowsFeatureUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'windowsQualityUpdatePolicies'; Expected = 'deviceManagement/windowsQualityUpdatePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'windowsQualityUpdateProfiles'; Expected = 'deviceManagement/windowsQualityUpdateProfiles'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'hardwareConfigurations'; Expected = 'deviceManagement/hardwareConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'GroupPolicyConfigurations'; Expected = 'deviceManagement/GroupPolicyConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'MobileAppConfigurations'; Expected = 'deviceAppManagement/mobileAppConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'ConfigurationPolicies'; Expected = 'deviceManagement/ConfigurationPolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'deviceCompliancePolicies'; Expected = 'deviceManagement/deviceCompliancePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'Intents'; Expected = 'deviceManagement/Intents'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Configuration Policies'; UrlName = 'ManagedAppPolicies'; Expected = 'deviceAppManagement/managedAppPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'Compliance Policies'; UrlName = 'deviceCompliancePolicies'; Expected = 'deviceManagement/deviceCompliancePolicies'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'App Protection'; UrlName = 'androidManagedAppProtection'; Expected = 'deviceAppManagement/androidManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'App Protection'; UrlName = 'iosManagedAppProtection'; Expected = 'deviceAppManagement/iosManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'App Protection'; UrlName = 'windowsManagedAppProtection'; Expected = 'deviceAppManagement/windowsManagedAppProtections'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'App Protection'; UrlName = 'mdmWindowsInformationProtectionPolicy'; Expected = 'deviceAppManagement/mdmWindowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'App Protection'; UrlName = 'targetedManagedAppConfiguration'; Expected = 'deviceAppManagement/targetedManagedAppConfigurations'; Id = 'A_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'App Protection'; UrlName = 'mobileAppConfigurations'; Expected = 'deviceAppManagement/mobileAppConfigurations'; Id = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
        @{ Page = 'the path mapping'; UrlName = 'windowsInformationProtectionPolicy'; Expected = 'deviceAppManagement/windowsInformationProtectionPolicies'; Id = 'T_0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b' }
    ) {
        $Response = Invoke-RemovePolicy -Request (New-RemoveRequest @{ URLName = $UrlName; ID = $Id }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
            $uri -ceq "https://graph.microsoft.com/beta/$Expected('$Id')" -and
            $type -eq 'DELETE' -and
            $tenant -ceq 'contoso.onmicrosoft.com'
        }
    }

    It 'accepts every policy family the policy list returns' {
        $Refused = foreach ($Definition in Get-CIPPIntunePolicyListDefinitions) {
            $Response = Invoke-RemovePolicy -Request (New-RemoveRequest @{ URLName = $Definition.Id }) -TriggerMetadata $null
            if ($Response.StatusCode -ne 200) { $Definition.Id }
        }
        $Refused | Should -BeNullOrEmpty
    }

    It 'returns 400 without calling Graph when <Case>' -ForEach @(
        @{ Case = 'URLName is missing'; Body = @{ URLName = $null } }
        @{ Case = 'URLName is the device collection'; Body = @{ URLName = 'managedDevices'; ID = 'de000001-0000-4000-8000-0000000000de' } }
        @{ Case = 'URLName is the script collection'; Body = @{ URLName = 'deviceManagementScripts' } }
        @{ Case = 'URLName is the Autopilot profile collection'; Body = @{ URLName = 'windowsAutopilotDeploymentProfiles' } }
        @{ Case = 'URLName is the role collection'; Body = @{ URLName = 'roleDefinitions' } }
        @{ Case = 'URLName is a known type followed by a path'; Body = @{ URLName = 'deviceConfigurations/0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b/assignments' } }
        @{ Case = 'URLName climbs out of the platform'; Body = @{ URLName = '../identity/conditionalAccess/policies' } }
        @{ Case = 'URLName is a known type with a character that is not shown'; Body = @{ URLName = "deviceConfigurations$([char]0x200B)" } }
        @{ Case = 'URLName is a list'; Body = @{ URLName = @('deviceConfigurations', 'intents') } }
        @{ Case = 'ID carries a path'; Body = @{ ID = '0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b/assign' } }
        @{ Case = 'ID carries a bracket and a query'; Body = @{ ID = "x')/assign?a=('" } }
        @{ Case = 'ID carries a space'; Body = @{ ID = 'T_0f1e2d3c x' } }
        @{ Case = 'ID ends in a newline'; Body = @{ ID = "0f1e2d3c-4b5a-4678-9a0b-1c2d3e4f5a6b`n" } }
        @{ Case = 'ID is a list'; Body = @{ ID = @('T_0f1e2d3c', 'A_0f1e2d3c') } }
        @{ Case = 'ID holds a letter outside A to Z'; Body = @{ ID = "T_0f1e2d3c$([char]0x212A)" } }
        @{ Case = 'tenantFilter is missing'; Body = @{ tenantFilter = $null } }
        @{ Case = 'tenantFilter is empty'; Body = @{ tenantFilter = '' } }
        @{ Case = 'ID is missing'; Body = @{ ID = $null } }
        @{ Case = 'ID is empty'; Body = @{ ID = '' } }
    ) {
        $Response = Invoke-RemovePolicy -Request (New-RemoveRequest $Body) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -Not -BeNullOrEmpty
        Should -Invoke New-GraphPostRequest -Times 0 -Exactly
    }
}
