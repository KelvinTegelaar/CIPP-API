# Pester tests for Invoke-RemoveSensitivityLabelPolicy and Invoke-ExecSensitivityLabelPolicyRetry

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Path = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-SensitivityLabel'

    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    $script:Logs = [System.Collections.Generic.List[object]]::new()
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) $script:Logs.Add([pscustomobject]@{ Sev = $Sev; message = $message }) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$($Exception.Exception.Message)" } }
    function New-ExoRequest {
        [CmdletBinding()]
        param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, $useSystemMailbox)
        $script:Calls.Add([pscustomobject]@{ cmdlet = $cmdlet; cmdParams = $cmdParams })
        if ($cmdlet -eq 'Get-LabelPolicy') {
            switch ($script:ReadMode) {
                'Throw' { throw 'The request was refused by Microsoft.' }
                'WriteError' { Write-Error 'Failed to get the Compliance URL for contoso.onmicrosoft.com, invalid URL - check the Anchor and try again.'; return }
                default { $script:Policies }
            }
        } elseif ($script:WriteFails) {
            throw 'The operation could not be performed.'
        }
    }

    . (Join-Path $Path 'Invoke-RemoveSensitivityLabelPolicy.ps1')
    . (Join-Path $Path 'Invoke-ExecSensitivityLabelPolicyRetry.ps1')

    function Invoke-Endpoint($Command, $Guid) {
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = $Command }
            Headers = @{}
            Query   = [pscustomobject]@{}
            Body    = [pscustomobject]@{ tenantFilter = 'contoso.onmicrosoft.com'; Guid = $Guid }
        }
        & "Invoke-$Command" -Request $Request -TriggerMetadata $null
    }
    function Get-Writes { @($script:Calls | Where-Object { $_.cmdlet -ne 'Get-LabelPolicy' }) }
}

Describe '<Command>' -ForEach @(
    @{ Command = 'RemoveSensitivityLabelPolicy'; Write = 'Remove-LabelPolicy' }
    @{ Command = 'ExecSensitivityLabelPolicyRetry'; Write = 'Set-LabelPolicy' }
) {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:ReadMode = 'Ok'
        $script:WriteFails = $false
        $script:Policies = @(
            [pscustomobject]@{ Name = 'Finance team'; Guid = 'aaaaaaaa-0000-0000-0000-000000000001'; DistributionSyncStatus = 'Error' }
            [pscustomobject]@{ Name = 'Finance team pilot'; Guid = 'aaaaaaaa-0000-0000-0000-000000000002'; DistributionSyncStatus = 'Error' }
        )
    }

    It 'answers 400 without any call when the policy GUID is missing or invalid' {
        foreach ($Guid in @('', 'Finance team', '00000000-0000-0000-0000-000000000000')) {
            (Invoke-Endpoint $Command $Guid).StatusCode | Should -Be 400
        }
        $script:Calls.Count | Should -Be 0
    }

    It 'acts on the policy with the selected GUID' {
        $Response = Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001'
        $Response.StatusCode | Should -Be 200
        $Writes = Get-Writes
        $Writes.Count | Should -Be 1
        $Writes[0].cmdlet | Should -Be $Write
        $Writes[0].cmdParams.Identity | Should -Be 'aaaaaaaa-0000-0000-0000-000000000001'
    }

    It 'answers 404 for a stale row when a replacement policy has the same name' {
        $script:Policies = @([pscustomobject]@{ Name = 'Finance team'; Guid = 'aaaaaaaa-0000-0000-0000-000000000002' })
        (Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001').StatusCode | Should -Be 404
        (Get-Writes).Count | Should -Be 0
    }

    It 'answers 404 when the tenant has no label policies at all' {
        $script:Policies = $null
        (Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001').StatusCode | Should -Be 404
    }

    It 'logs a refused request as a warning, not an error: <Case>' -ForEach @(
        @{ Case = 'no valid GUID'; Guid = 'Finance team' }
        @{ Case = 'policy not found'; Guid = 'aaaaaaaa-0000-0000-0000-000000000009' }
    ) {
        $script:Logs.Clear()
        $null = Invoke-Endpoint $Command $Guid
        @($script:Logs.Sev) | Should -Be @('Warning')
    }

    It 'logs success as information and a failed read or write as an error' {
        $script:Logs.Clear()
        $null = Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001'
        $script:ReadMode = 'Throw'
        $null = Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001'
        $script:ReadMode = 'Ok'
        $script:WriteFails = $true
        $null = Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001'
        @($script:Logs.Sev) | Should -Be @('Info', 'Error', 'Error')
    }

    It 'answers 500, never 404 or success, when the read <ReadMode>' -ForEach @(
        @{ ReadMode = 'Throw' }
        @{ ReadMode = 'WriteError' }
    ) {
        $script:ReadMode = $ReadMode
        $Response = Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001'
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Could not read the label policies*'
        (Get-Writes).Count | Should -Be 0
    }

    It 'answers 500 with no success text when Microsoft refuses the write' {
        $script:WriteFails = $true
        $Response = Invoke-Endpoint $Command 'aaaaaaaa-0000-0000-0000-000000000001'
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed to *'
        $Response.Body.Results | Should -Not -BeLike 'Deleted*'
        $Response.Body.Results | Should -Not -BeLike 'Asked Microsoft*'
    }
}

Describe 'ExecSensitivityLabelPolicyRetry request' {
    It 'sends RetryDistribution and nothing else besides the Guid' {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:ReadMode = 'Ok'
        $script:WriteFails = $false
        $script:Policies = @([pscustomobject]@{ Name = 'Finance team'; Guid = 'aaaaaaaa-0000-0000-0000-000000000001'; DistributionSyncStatus = 'Error' })
        $null = Invoke-Endpoint 'ExecSensitivityLabelPolicyRetry' 'aaaaaaaa-0000-0000-0000-000000000001'
        $Params = (Get-Writes)[0].cmdParams
        $Params.RetryDistribution | Should -BeTrue
        @($Params.Keys | Sort-Object) | Should -Be @('Identity', 'RetryDistribution')
    }

    It 'answers 400 without a write when the policy has not reported a distribution error: <Status>' -ForEach @(
        @{ Status = 'Success' }
        @{ Status = 'Pending' }
        @{ Status = 'Unknown' }
        @{ Status = $null }
    ) {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:ReadMode = 'Ok'
        $script:WriteFails = $false
        $script:Policies = @([pscustomobject]@{ Name = 'Finance team'; Guid = 'aaaaaaaa-0000-0000-0000-000000000001'; DistributionSyncStatus = $Status })
        $script:Logs.Clear()
        $Response = Invoke-Endpoint 'ExecSensitivityLabelPolicyRetry' 'aaaaaaaa-0000-0000-0000-000000000001'
        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        $Response.Body.Results | Should -BeLike "*has not reported a distribution error*"
        (Get-Writes).Count | Should -Be 0
        @($script:Logs.Sev) | Should -Be @('Warning')
    }
}
