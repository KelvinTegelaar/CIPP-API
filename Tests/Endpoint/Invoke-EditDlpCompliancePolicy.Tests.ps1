BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, $useSystemMailbox) $script:ExoCalls.Add([pscustomobject]@{ Cmdlet = $cmdlet; Params = $cmdParams }) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-EditDlpCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function New-EditRequest {
        param($Body)
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'EditDlpCompliancePolicy' }; Headers = @{}; Query = [pscustomobject]@{}; Body = [pscustomobject]$Body }
    }
}

Describe 'Invoke-EditDlpCompliancePolicy' {
    BeforeEach { $script:ExoCalls = [System.Collections.Generic.List[object]]::new() }

    It 'sets the mode <Mode>' -ForEach @(
        @{ Mode = 'Enable' }
        @{ Mode = 'Disable' }
        @{ Mode = 'TestWithNotifications' }
        @{ Mode = 'TestWithoutNotifications' }
    ) {
        $Response = Invoke-EditDlpCompliancePolicy -Request (New-EditRequest @{ tenantFilter = 'contoso.com'; Identity = 'Policy1'; Mode = $Mode }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $script:ExoCalls[0].Cmdlet | Should -Be 'Set-DlpCompliancePolicy'
        $script:ExoCalls[0].Params.Keys | Sort-Object | Should -Be @('Identity', 'Mode')
        $script:ExoCalls[0].Params.Mode | Should -Be $Mode
    }

    It 'maps the legacy State <State> to Mode <Mode>' -ForEach @(
        @{ State = 'enable'; Mode = 'Enable' }
        @{ State = 'disable'; Mode = 'Disable' }
    ) {
        $Response = Invoke-EditDlpCompliancePolicy -Request (New-EditRequest @{ tenantFilter = 'contoso.com'; Identity = 'Policy1'; State = $State }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $script:ExoCalls[0].Params.Keys | Sort-Object | Should -Be @('Identity', 'Mode')
        $script:ExoCalls[0].Params.Mode | Should -Be $Mode
    }

    It 'rejects an unknown mode without calling Exchange' {
        $Response = Invoke-EditDlpCompliancePolicy -Request (New-EditRequest @{ tenantFilter = 'contoso.com'; Identity = 'Policy1'; Mode = 'Audit' }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 400
        $script:ExoCalls.Count | Should -Be 0
    }
}
