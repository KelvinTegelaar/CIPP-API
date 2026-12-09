BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function New-ExoRequest {
        [CmdletBinding()]
        param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox, [switch]$StreamPages)
    }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = "$($Exception.Exception.Message)" } }

    . (Join-Path $Public 'Format-CIPPCompliancePolicyParams.ps1')
    . (Join-Path $Public 'ConvertTo-CIPPComplianceSetParams.ps1')
    . (Join-Path $Public 'Set-CIPPRetentionCompliancePolicy.ps1')

    $script:Tenant = 'target.onmicrosoft.com'
    $script:NewTemplate = {
        '{"name":"Main Retention Policy","comments":"Seven years","RuleParams":{"RetentionDuration":"2555","RetentionComplianceAction":"Keep","Name":"Main Retention Policy","ExpirationDateOption":"ModificationAgeInDays"},"ExchangeLocation":"All","Enabled":true,"RestrictiveRetention":false,"GUID":"02ab8596-a69a-4cb8-99ef-da759076079c"}' | ConvertFrom-Json
    }
}

Describe 'Set-CIPPRetentionCompliancePolicy' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Policies = @()
        $script:Rules = @()
        $script:Labels = @([PSCustomObject]@{ Name = 'Contracts'; Guid = '6d4a7515-ed5e-4784-b093-2728dd6234a4' })
        $script:FailCmdlet = $null
        $script:NoPayloadCmdlet = $null
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq $script:FailCmdlet) { throw 'The policy is being deployed.' }
            if ($cmdlet -eq 'Get-ComplianceTag') { return $script:Labels }
            $Rows = @(
                if ($cmdlet -eq 'Get-RetentionCompliancePolicy') { $script:Policies }
                if ($cmdlet -eq 'Get-RetentionComplianceRule') { $script:Rules }
            )
            if ($cmdlet -eq $script:NoPayloadCmdlet) { $Rows = $null }
            if ($StreamPages) { return [PSCustomObject]@{ Value = $Rows } }
            return $Rows
        }
    }

    It 'creates the policy with the template comment and its rule' {
        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test'

        $Result | Should -Be "Created retention compliance policy 'Main Retention Policy' in $($script:Tenant). Created rule 'Main Retention Policy'."
        $NewPolicy = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionCompliancePolicy' })[0]
        $NewPolicy.Params['Comment'] | Should -Be 'Seven years'
        $NewRule = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })[0]
        $NewRule.Params['Policy'] | Should -Be 'Main Retention Policy'
        $NewRule.Params['RetentionDuration'] | Should -Be '2555'
    }

    It 'throws naming the rule step when the policy was created but the rule failed' {
        $script:FailCmdlet = 'New-RetentionComplianceRule'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' } |
            Should -Throw "Created retention compliance policy 'Main Retention Policy' in $($script:Tenant). Could not deploy its retention rule 'Main Retention Policy': The policy is being deployed."
    }

    It 'throws when the policy itself could not be deployed' {
        $script:FailCmdlet = 'New-RetentionCompliancePolicy'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' } |
            Should -Throw "Could not create retention compliance policy 'Main Retention Policy' in $($script:Tenant): The policy is being deployed."
        $script:Calls.Where({ $_.Cmdlet -like '*RetentionComplianceRule' -and $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'sends no writes when the <Lookup> read fails or has no payload' -ForEach @(
        @{ Lookup = 'Get-RetentionCompliancePolicy' }
        @{ Lookup = 'Get-RetentionComplianceRule' }
    ) {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $Template = & $script:NewTemplate
        $script:FailCmdlet = $Lookup

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } | Should -Throw
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0

        $script:FailCmdlet = $null
        $script:NoPayloadCmdlet = $Lookup

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } | Should -Throw
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'sends no writes when the target tenant lacks the label named in <Field>' -ForEach @(
        @{ Field = 'ApplyComplianceTag' }
        @{ Field = 'PublishComplianceTag' }
    ) {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ $Field = 'Missing label' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } |
            Should -Throw "*Retention label 'Missing label' was not found*"
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'reports a different label already published by the target policy before writing' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = 'Contracts' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } |
            Should -Throw "*does not publish 'Contracts'*"
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'updates the rule already under the policy, matched by policy GUID' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @(
            [PSCustomObject]@{ Name = 'Main Retention Policy'; Policy = 'a705c7a0-2179-4385-ae80-b1711b8c0f67' }
            [PSCustomObject]@{ Name = 'Portal Rule'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' }
        )

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test'

        $Result | Should -BeLike "Updated retention compliance policy*Updated rule 'Portal Rule'."
        $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' }).Count | Should -Be 0
        $SetRule = $script:Calls.Where({ $_.Cmdlet -eq 'Set-RetentionComplianceRule' })[0]
        $SetRule.Params['Identity'] | Should -Be 'Portal Rule'
        $SetRule.Params.ContainsKey('Policy') | Should -BeFalse
    }

    It 'creates an apply-label rule without a rule name when the template references <Reference>' -ForEach @(
        @{ Reference = 'Contracts' }
        @{ Reference = '6d4a7515-ed5e-4784-b093-2728dd6234a4' }
    ) {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ Name = 'Contracts rule'; ApplyComplianceTag = $Reference; ContentMatchQuery = 'contract' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $NewRule = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })[0]
        $NewRule.Params.ContainsKey('Name') | Should -BeFalse
        $NewRule.Params['ApplyComplianceTag'] | Should -Be 'Contracts'
        $NewRule.Params['Policy'] | Should -Be 'Main Retention Policy'
        $Result | Should -BeLike "*Created rule for label 'Contracts'."
    }

    It 'creates a publish-label rule without a rule name when the template references <Reference>' -ForEach @(
        @{ Reference = 'Contracts' }
        @{ Reference = 'c2552c00-4837-4a25-9c1c-f46e54d767af,Contracts' }
    ) {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = $Reference }

        $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $NewRule = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })[0]
        $NewRule.Params.ContainsKey('Name') | Should -BeFalse
        $NewRule.Params['PublishComplianceTag'] | Should -Be 'Contracts'
    }

    It 'does not update a rule that publishes a label, which Set-RetentionComplianceRule cannot change, even with other settings' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; PublishComplianceTag = 'Contracts'; RetentionComplianceAction = 'Delete' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $script:Calls.Where({ $_.Cmdlet -eq 'Set-RetentionComplianceRule' }).Count | Should -Be 0
        $Result | Should -BeLike "*Rule 'ctptr-cda4ad5b' has nothing to update."
    }

    It 'creates a captured apply-label rule with only the settings Microsoft takes beside a label' {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ Name = 'ctaptr-63eda552'; ApplyComplianceTag = 'Contracts'; ContentMatchQuery = 'contract'; RetentionComplianceAction = 'Delete'; Comment = 'Contracts' }

        $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $NewRule = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })[0]
        @($NewRule.Params.Keys | Sort-Object) | Should -Be @('ApplyComplianceTag', 'ContentMatchQuery', 'Policy', 'RetentionComplianceAction')
    }

    It 'creates a publish-label rule without a content query, which Microsoft does not take beside a published label' {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; PublishComplianceTag = 'Contracts'; RetentionComplianceAction = 'Delete'; ContentMatchQuery = 'contract'; ContentDateFrom = '2020-01-01T00:00:00' }

        $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $NewRule = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })[0]
        @($NewRule.Params.Keys | Sort-Object) | Should -Be @('Policy', 'PublishComplianceTag', 'RetentionComplianceAction')
    }

    It 'sends no writes for an apply-label template with a date range when the rule would be created' {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ ApplyComplianceTag = 'Contracts'; ContentDateFrom = '2020-01-01T00:00:00'; ContentDateTo = '2021-01-01T00:00:00' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } |
            Should -Throw "Nothing was deployed to $($script:Tenant): the template limits label 'Contracts' to a date range*remove both from the template."
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'sends no writes for an apply-label template with a date range when the rule exists' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'ctaptr-63eda552'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ ApplyComplianceTag = 'Contracts'; ContentDateFrom = '2020-01-01T00:00:00'; ContentDateTo = '2021-01-01T00:00:00' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } |
            Should -Throw "Nothing was deployed to $($script:Tenant): the template limits label 'Contracts' to a date range*remove both from the template."
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'sends a one-label <Kind> template exactly as before' -ForEach @(
        @{ Kind = 'apply'; Rule = @{ Name = 'ctaptr-63eda552'; ApplyComplianceTag = 'Contracts'; ContentMatchQuery = 'contract'; RetentionComplianceAction = 'Delete' }; Expected = 'New-RetentionComplianceRule ApplyComplianceTag=Contracts ContentMatchQuery=contract Policy=Main Retention Policy RetentionComplianceAction=Delete' }
        @{ Kind = 'publish'; Rule = @{ Name = 'ctptr-cda4ad5b'; PublishComplianceTag = 'Contracts'; RetentionComplianceAction = 'Delete' }; Expected = 'New-RetentionComplianceRule Policy=Main Retention Policy PublishComplianceTag=Contracts RetentionComplianceAction=Delete' }
    ) {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]$Rule

        $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $Writes = @(foreach ($Call in $script:Calls.Where({ $_.Cmdlet -like '*-RetentionComplianceRule' -and $_.Cmdlet -notlike 'Get-*' })) {
                (@($Call.Cmdlet) + @(foreach ($Key in ($Call.Params.Keys | Sort-Object)) { "$Key=$($Call.Params[$Key])" })) -join ' '
            })
        $Writes | Should -Be @($Expected)
    }

    It 'updates an apply-label rule with the same settings it was created with' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'ctaptr-63eda552'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ Name = 'ctaptr-63eda552'; ApplyComplianceTag = 'Contracts'; ContentMatchQuery = 'contract'; RetentionComplianceAction = 'Delete'; Comment = 'Contracts' }

        $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $SetRule = $script:Calls.Where({ $_.Cmdlet -eq 'Set-RetentionComplianceRule' })[0]
        @($SetRule.Params.Keys | Sort-Object) | Should -Be @('ApplyComplianceTag', 'ContentMatchQuery', 'Identity', 'RetentionComplianceAction')
        $SetRule.Params['Identity'] | Should -Be 'ctaptr-63eda552'
    }

    It 'says the label decides the retention period when the template also holds one' {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ ApplyComplianceTag = 'Contracts'; RetentionDuration = '2555' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })[0].Params.ContainsKey('RetentionDuration') | Should -BeFalse
        $Result | Should -BeLike "*Created rule for label 'Contracts'. Label 'Contracts' sets how long content is kept, so the template's retention period was not used."
    }

    It 'keeps every setting of a rule with a retention period' {
        $Template = & $script:NewTemplate
        $Template.RuleParams | Add-Member -NotePropertyMembers @{ Comment = 'Seven years'; ContentMatchQuery = 'contract' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $NewRule = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })[0]
        @($NewRule.Params.Keys | Sort-Object) | Should -Be @('Comment', 'ContentMatchQuery', 'ExpirationDateOption', 'Name', 'Policy', 'RetentionComplianceAction', 'RetentionDuration')
        $Result | Should -BeLike "*Created rule 'Main Retention Policy'."
    }

    It 'recognizes the requested published label even when it is not the first rule' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @(
            [PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public' }
            [PSCustomObject]@{ Name = 'ctptr-cda4ad5c'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts' }
        )
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = 'Contracts' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $script:Calls.Where({ $_.Cmdlet -eq 'Set-RetentionComplianceRule' }).Count | Should -Be 0
        $Result | Should -BeLike "*Rule 'ctptr-cda4ad5c' has nothing to update."
    }

    It 'still creates the rule of an existing policy whose update Purview refuses, then reports the refusal' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:FailCmdlet = 'Set-RetentionCompliancePolicy'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' } |
            Should -Throw "Could not update retention compliance policy 'Main Retention Policy' in $($script:Tenant): The policy is being deployed. Created rule 'Main Retention Policy'."
        $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' }).Count | Should -Be 1
    }
}
