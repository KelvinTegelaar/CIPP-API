BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox, [switch]$StreamPages) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = "$($Exception.Exception.Message)" } }
    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }

    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'
    . (Join-Path $Public 'Format-CIPPCompliancePolicyParams.ps1')
    . (Join-Path $Public 'ConvertTo-CIPPComplianceSetParams.ps1')
    . (Join-Path $Public 'Set-CIPPRetentionCompliancePolicy.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPStandards/Public/Standards/Invoke-CIPPStandardRetentionCompliancePolicyTemplate.ps1')
}

Describe 'Invoke-CIPPStandardRetentionCompliancePolicyTemplate' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Policies = @()
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            $Rows = @(if ($cmdlet -eq 'Get-RetentionCompliancePolicy') { $script:Policies })
            if ($StreamPages) { return [PSCustomObject]@{ Value = $Rows } }
            return $Rows
        }
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = '{"name":"Locked policy","ExchangeLocation":"All","RestrictiveRetention":true,"RuleParams":{"RetentionDuration":"2555","RetentionComplianceAction":"Keep"}}' } }
    }

    It 'never sends Preservation Lock from a template that holds it (<Cmdlet>)' -ForEach @(
        @{ Cmdlet = 'New-RetentionCompliancePolicy' }
        @{ Cmdlet = 'Set-RetentionCompliancePolicy' }
    ) {
        if ($Cmdlet -like 'Set-*') { $script:Policies = @([PSCustomObject]@{ Name = 'Locked policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' }) }

        Invoke-CIPPStandardRetentionCompliancePolicyTemplate -Tenant 'contoso.onmicrosoft.com' -Settings ([PSCustomObject]@{ remediate = $true; retentionCompliancePolicyTemplate = @('tpl-1') })

        $PolicyCall = $script:Calls.Where({ $_.Cmdlet -eq $Cmdlet })[0]
        $PolicyCall.Params['Identity'] ?? $PolicyCall.Params['Name'] | Should -Be 'Locked policy'
        $PolicyCall.Params.ContainsKey('RestrictiveRetention') | Should -BeFalse
    }
}
