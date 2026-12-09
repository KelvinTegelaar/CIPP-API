BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-Retention/Invoke-EditRetentionCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Edit {
        param([string]$Json)
        Invoke-EditRetentionCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'EditRetentionCompliancePolicy' }
                Headers = @{}
                Query   = [pscustomobject]@{}
                Body    = $Json | ConvertFrom-Json
            }) -TriggerMetadata $null
    }
}

Describe 'Invoke-EditRetentionCompliancePolicy policy type' {
    BeforeEach { Mock New-ExoRequest {} }

    It 'uses <Expected> for a row of Type <Type>' -ForEach @(
        @{ Type = 'AppRetention'; Expected = 'Set-AppRetentionCompliancePolicy' }
        @{ Type = 'Hold'; Expected = 'Set-RetentionCompliancePolicy' }
        @{ Type = 'Type'; Expected = 'Set-RetentionCompliancePolicy' }
    ) {
        $Response = Invoke-Edit -Json ('{"tenantFilter":"contoso.com","Identity":"Teams chats","State":"disable","Type":"' + $Type + '"}')

        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq $Expected -and $cmdParams['Identity'] -eq 'Teams chats' -and $cmdParams['Enabled'] -eq $false -and $AsApp
        }
    }

    It 'uses Set-RetentionCompliancePolicy when no Type is sent' {
        $Response = Invoke-Edit -Json '{"tenantFilter":"contoso.com","Identity":"Mail","State":"enable"}'

        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-RetentionCompliancePolicy' -and $cmdParams['Enabled'] -eq $true }
    }

    It 'answers 404 when Microsoft cannot find the named <Type> policy (<Kind>)' -ForEach @(
        @{ Type = 'AppRetention'; Kind = 'read'; Message = "Ex6F9304|Microsoft.Exchange.Configuration.Tasks.ManagementObjectNotFoundException|The operation couldn't be performed because object 'Teams chats' couldn't be found on 'FfoConfigurationSession'." }
        @{ Type = 'Hold'; Kind = 'read'; Message = "Ex6F9304|Microsoft.Exchange.Configuration.Tasks.ManagementObjectNotFoundException|The operation couldn't be performed because object 'Teams chats' couldn't be found on 'FfoConfigurationSession'." }
        @{ Type = 'AppRetention'; Kind = 'write'; Message = '|Microsoft.Exchange.Management.UnifiedPolicy.ErrorPolicyNotFoundException|Policy "Teams chats" wasn''t found.  Make sure you typed the policy name correctly.' }
        @{ Type = 'Hold'; Kind = 'write'; Message = '|Microsoft.Exchange.Management.UnifiedPolicy.ErrorPolicyNotFoundException|Policy "Teams chats" wasn''t found.  Make sure you typed the policy name correctly.' }
    ) {
        Mock New-ExoRequest { throw $Message }

        $Response = Invoke-Edit -Json ('{"tenantFilter":"contoso.com","Identity":"Teams chats","State":"disable","Type":"' + $Type + '"}')

        $Response.StatusCode | Should -Be 404
    }

    It 'answers 500 when Microsoft refuses the app policy change' {
        Mock New-ExoRequest { throw 'Policy is locked' }

        $Response = Invoke-Edit -Json '{"tenantFilter":"contoso.com","Identity":"Teams chats","State":"disable","Type":"AppRetention"}'

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed updating*Policy is locked*'
    }
}

Describe 'Invoke-EditRetentionCompliancePolicy when Exchange setup fails' {
    BeforeAll {
        function New-ExoRequest {
            [CmdletBinding()]
            param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox)
            Write-Error 'Failed to get the Compliance URL'
        }
    }

    It 'answers 500 when Exchange writes a non-terminating error before disabling an app policy' {
        $ErrorActionPreference = 'Continue'

        $Response = Invoke-Edit -Json '{"tenantFilter":"contoso.com","Identity":"Teams chats","State":"disable","Type":"AppRetention"}' 2>$null

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed updating*Failed to get the Compliance URL*'
    }
}
