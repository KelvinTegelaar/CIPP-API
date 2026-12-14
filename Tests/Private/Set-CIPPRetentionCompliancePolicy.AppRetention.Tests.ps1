BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox, [switch]$StreamPages) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = "$($Exception.Exception.Message)" } }

    . (Join-Path $Public 'Format-CIPPCompliancePolicyParams.ps1')
    . (Join-Path $Public 'ConvertTo-CIPPComplianceSetParams.ps1')
    . (Join-Path $Public 'Set-CIPPRetentionCompliancePolicy.ps1')

    $script:Tenant = 'target.onmicrosoft.com'
    $script:Template = '{"name":"7 Year Retention","RuleParams":{"RetentionDuration":"2555","RetentionComplianceAction":"Keep"},"ExchangeLocation":"All","Enabled":true}' | ConvertFrom-Json
}

Describe 'Set-CIPPRetentionCompliancePolicy with an app retention policy of the same name' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        Mock Write-LogMessage {}
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            switch ($cmdlet) {
                'Get-RetentionCompliancePolicy' { [PSCustomObject]@{ Value = @() } }
                'Get-AppRetentionCompliancePolicy' { [PSCustomObject]@{ Name = '7 Year Retention'; Guid = '22222222-2222-2222-2222-222222222222'; Type = 'AppRetention' } }
                'Get-AppRetentionComplianceRule' { [PSCustomObject]@{ Name = '7 Year Retention'; Policy = '22222222-2222-2222-2222-222222222222' } }
                'New-RetentionCompliancePolicy' { throw "A compliance policy with name '7 Year Retention' already exists in scenario(s) 'AppRetention'." }
            }
        }
    }

    It 'never changes the app policy and fails with Microsoft''s refusal' {
        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $script:Template -APIName 'Test' } |
            Should -Throw "Could not create retention compliance policy '7 Year Retention' in $($script:Tenant): A compliance policy with name '7 Year Retention' already exists in scenario(s) 'AppRetention'."

        @($script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Cmdlet) | Should -Be @('New-RetentionCompliancePolicy')
        $script:Calls.Where({ $_.Cmdlet -like '*AppRetention*' }).Count | Should -Be 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }
}
