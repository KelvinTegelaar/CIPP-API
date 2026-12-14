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

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-Retention/Invoke-RemoveRetentionCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Remove {
        param([string]$Json)
        Invoke-RemoveRetentionCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'RemoveRetentionCompliancePolicy' }
                Headers = @{}
                Query   = [pscustomobject]@{}
                Body    = $Json | ConvertFrom-Json
            }) -TriggerMetadata $null
    }
}

Describe 'Invoke-RemoveRetentionCompliancePolicy' {
    BeforeEach { Mock New-ExoRequest {} }

    It 'uses <Expected> for a row of Type <Type>' -ForEach @(
        @{ Type = 'AppRetention'; Expected = 'Remove-AppRetentionCompliancePolicy' }
        @{ Type = 'Hold'; Expected = 'Remove-RetentionCompliancePolicy' }
        @{ Type = 'Type'; Expected = 'Remove-RetentionCompliancePolicy' }
    ) {
        $Response = Invoke-Remove -Json ('{"tenantFilter":"contoso.com","Identity":"Teams chats","Type":"' + $Type + '"}')

        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq $Expected -and $cmdParams['Identity'] -eq 'Teams chats' -and -not $cmdParams.ContainsKey('ForceDeletion') -and $AsApp
        }
    }

    It 'uses Remove-RetentionCompliancePolicy when no Type is sent' {
        Invoke-Remove -Json '{"tenantFilter":"contoso.com","Identity":"Mail"}' | Out-Null

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Remove-RetentionCompliancePolicy' }
    }

    It 'passes ForceDeletion to an app policy removal' {
        Invoke-Remove -Json '{"tenantFilter":"contoso.com","Identity":"Teams chats","Type":"AppRetention","ForceDeletion":true}' | Out-Null

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Remove-AppRetentionCompliancePolicy' -and $cmdParams['ForceDeletion'] -eq $true }
    }

    It 'answers 404 when Microsoft cannot find the named <Type> policy (<Kind>)' -ForEach @(
        @{ Type = 'AppRetention'; Kind = 'read'; Message = "Ex6F9304|Microsoft.Exchange.Configuration.Tasks.ManagementObjectNotFoundException|The operation couldn't be performed because object 'Teams chats' couldn't be found on 'FfoConfigurationSession'." }
        @{ Type = 'Hold'; Kind = 'read'; Message = "Ex6F9304|Microsoft.Exchange.Configuration.Tasks.ManagementObjectNotFoundException|The operation couldn't be performed because object 'Teams chats' couldn't be found on 'FfoConfigurationSession'." }
        @{ Type = 'AppRetention'; Kind = 'write'; Message = '|Microsoft.Exchange.Management.UnifiedPolicy.ErrorPolicyNotFoundException|Policy "Teams chats" wasn''t found.  Make sure you typed the policy name correctly.' }
        @{ Type = 'Hold'; Kind = 'write'; Message = '|Microsoft.Exchange.Management.UnifiedPolicy.ErrorPolicyNotFoundException|Policy "Teams chats" wasn''t found.  Make sure you typed the policy name correctly.' }
    ) {
        Mock New-ExoRequest { throw $Message }

        $Response = Invoke-Remove -Json ('{"tenantFilter":"contoso.com","Identity":"Teams chats","Type":"' + $Type + '"}')

        $Response.StatusCode | Should -Be 404
    }

    It 'answers 500 when Microsoft refuses the removal' {
        Mock New-ExoRequest { throw 'Policy is locked' }

        $Response = Invoke-Remove -Json '{"tenantFilter":"contoso.com","Identity":"Teams chats","Type":"AppRetention"}'

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed to delete*Policy is locked*'
    }
}

Describe 'Invoke-RemoveRetentionCompliancePolicy when Exchange setup fails' {
    BeforeAll {
        function New-ExoRequest {
            [CmdletBinding()]
            param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox)
            Write-Error 'Failed to get the Compliance URL'
        }
    }

    It 'answers 500 when Exchange writes a non-terminating error before deleting an app policy' {
        $ErrorActionPreference = 'Continue'

        $Response = Invoke-Remove -Json '{"tenantFilter":"contoso.com","Identity":"Teams chats","Type":"AppRetention"}' 2>$null

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed to delete*Failed to get the Compliance URL*'
    }
}
