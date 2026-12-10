BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Get-CippTable { param($tablename) @{} }
    function Add-CIPPAzDataTableEntity { param([switch]$Force, $Entity) $script:LastEntity = $Entity }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$($Exception.Exception.Message)" } }
    function New-ExoRequest {
        [CmdletBinding()]
        param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, [switch]$StreamPages)
    }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Format-CIPPCompliancePolicyParams.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-Retention/Invoke-AddRetentionCompliancePolicyTemplate.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    $script:Request = [pscustomobject]@{
        Params  = @{ CIPPEndpoint = 'AddRetentionCompliancePolicyTemplate' }
        Headers = @{}
        Body    = [pscustomobject]@{ tenantFilter = 'source.onmicrosoft.com'; Identity = 'Contracts policy' }
    }
    $script:Policy = [pscustomobject]@{ Name = 'Contracts policy'; Enabled = $true; ExchangeLocation = @('Contracts mailbox'); RestrictiveRetention = $false }
    $script:Labels = @(
        [pscustomobject]@{ Name = 'Public'; Guid = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11' }
        [pscustomobject]@{ Name = 'Contracts'; Guid = '6d4a7515-ed5e-4784-b093-2728dd6234a4' }
    )
}

Describe 'Invoke-AddRetentionCompliancePolicyTemplate' {
    BeforeEach {
        $script:LastEntity = $null
        $script:Rule = $null
        $script:RuleReadFailure = $false
        $script:RuleReadBlank = $false
        $script:FailCmdlet = $null
        Mock New-ExoRequest {
            if ($cmdlet -eq $script:FailCmdlet) { throw 'Purview could not answer.' }
            if ($cmdlet -eq 'Get-RetentionCompliancePolicy') { return $script:Policy }
            if ($cmdlet -eq 'Get-RetentionComplianceRule') {
                if ($script:RuleReadFailure) { throw 'Purview could not read the rules.' }
                if ($StreamPages) {
                    $Rows = @(foreach ($Row in $script:Rule) { $Row })
                    if ($script:RuleReadBlank) { $Rows = $null }
                    return [pscustomobject]@{ Value = $Rows }
                }
                return $script:Rule
            }
            if ($cmdlet -eq 'Get-ComplianceTag') { return $script:Labels }
        }
    }

    It 'does not save a policy-only template if the source rule read fails' {
        $script:RuleReadFailure = $true

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Purview could not read the rules.*'
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'creates a policy-only template when Purview confirms the policy has no rules' {
        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 200
        ($script:LastEntity.JSON | ConvertFrom-Json).RuleParams | Should -BeNullOrEmpty
    }

    It 'does not save a policy-only template when the source rule response is blank' {
        $script:RuleReadBlank = $true

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 500
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'stores the name of the label an apply-label rule applies, not its GUID' {
        $script:Rule = [pscustomobject]@{ Name = 'ctaptr-63eda552'; Policy = 'babf581e-3d78-4769-a492-bb4cf932ce1f'; ApplyComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4'; PublishComplianceTag = ''; ContentMatchQuery = 'contract'; RetentionComplianceAction = 'Delete'; RetentionDuration = $null; Comment = ''; ExpirationDateOption = ''; ContentDateFrom = $null; ContentDateTo = $null }

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 200
        $RuleParams = ($script:LastEntity.JSON | ConvertFrom-Json).RuleParams
        $RuleParams.ApplyComplianceTag | Should -Be 'Contracts'
        @($RuleParams.PSObject.Properties.Name | Sort-Object) | Should -Be @('ApplyComplianceTag', 'ContentMatchQuery', 'Name', 'RetentionComplianceAction')
    }

    It 'stores the name of the label a publish-label rule publishes, without the GUID Microsoft puts before it' {
        $script:Rule = [pscustomobject]@{ Name = 'ctptr-cda4ad5b'; Policy = 'babf581e-3d78-4769-a492-bb4cf932ce1f'; ApplyComplianceTag = $null; PublishComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts'; ContentMatchQuery = ''; RetentionComplianceAction = 'Delete'; RetentionDuration = $null; Comment = ''; ExpirationDateOption = '' }

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 200
        $RuleParams = ($script:LastEntity.JSON | ConvertFrom-Json).RuleParams
        $RuleParams.PublishComplianceTag | Should -Be 'Contracts'
        $RuleParams.PublishComplianceTag -is [string] | Should -BeTrue
        @($RuleParams.PSObject.Properties.Name | Sort-Object) | Should -Be @('Name', 'PublishComplianceTag', 'RetentionComplianceAction')
    }

    It 'stores every label a policy publishes through several rules, by name' {
        $script:Rule = @(
            [pscustomobject]@{ Name = 'ctptr-cda4ad5b'; Policy = 'babf581e-3d78-4769-a492-bb4cf932ce1f'; PublishComplianceTag = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public'; RetentionComplianceAction = 'Delete' }
            [pscustomobject]@{ Name = 'ctptr-cda4ad5c'; Policy = 'babf581e-3d78-4769-a492-bb4cf932ce1f'; PublishComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts'; RetentionComplianceAction = 'Delete' }
        )

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 200
        $RuleParams = ($script:LastEntity.JSON | ConvertFrom-Json).RuleParams
        @($RuleParams.PublishComplianceTag) | Should -Be @('Public', 'Contracts')
        @($RuleParams.PSObject.Properties.Name | Sort-Object) | Should -Be @('Name', 'PublishComplianceTag', 'RetentionComplianceAction')
    }

    It 'stores no template for a policy with several rules that do not all publish a label' {
        $script:Rule = @(
            [pscustomobject]@{ Name = 'ctptr-cda4ad5b'; PublishComplianceTag = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public'; RetentionComplianceAction = 'Delete' }
            [pscustomobject]@{ Name = 'ctaptr-63eda552'; ApplyComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4'; RetentionComplianceAction = 'Delete' }
        )

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*has 2 rules. A template can hold several rules only when each one publishes a label.'
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'stores no template when the <Lookup> read fails' -ForEach @(
        @{ Lookup = 'Get-RetentionCompliancePolicy' }
        @{ Lookup = 'Get-ComplianceTag' }
    ) {
        $script:Rule = [pscustomobject]@{ Name = 'ctaptr-63eda552'; ApplyComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4'; RetentionComplianceAction = 'Delete' }
        $script:FailCmdlet = $Lookup

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Purview could not answer.*'
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'stores no template when the applied label cannot be found' {
        $script:Rule = [pscustomobject]@{ Name = 'ctaptr-63eda552'; ApplyComplianceTag = '0f0e0d0c-0b0a-4909-8807-060504030201'; RetentionComplianceAction = 'Delete' }

        $Response = Invoke-AddRetentionCompliancePolicyTemplate -Request $script:Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike "*Retention label '0f0e0d0c-0b0a-4909-8807-060504030201' applied by the rule was not found*"
        $script:LastEntity | Should -BeNullOrEmpty
    }
}
