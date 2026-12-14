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
        $script:Labels = @(
            [PSCustomObject]@{ Name = 'Contracts'; Guid = '6d4a7515-ed5e-4784-b093-2728dd6234a4' }
            [PSCustomObject]@{ Name = 'Public'; Guid = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11' }
        )
        $script:FailCmdlet = $null
        $script:FailPublishTag = $null
        $script:NoPayloadCmdlet = $null
        $script:NonTerminatingFailure = $null
        $script:FailMessage = 'The policy is being deployed.'
        $script:LockTakes = $null
        $script:LockApplied = $false
        $script:ReadBack = $null
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $(if ($cmdParams) { $cmdParams.Clone() }) })
            if ($cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.Identity) {
                switch ($script:ReadBack) {
                    'fails' { throw 'The read timed out.' }
                    'non-terminating' { Write-Error 'Failed to get the Compliance URL.'; return }
                    'empty' { return }
                }
                return [PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RestrictiveRetention = $script:LockApplied; Enabled = $true }
            }
            if ($cmdParams.RestrictiveRetention) { $script:LockApplied = $script:LockTakes ?? ($cmdlet -notin @($script:FailCmdlet, $script:NonTerminatingFailure)) }
            if ($cmdlet -eq $script:NonTerminatingFailure) {
                Write-Error 'Failed to get the Compliance URL.'
                return
            }
            if ($cmdlet -eq $script:FailCmdlet) { throw $script:FailMessage }
            if ($script:FailPublishTag -and $cmdParams.PublishComplianceTag -eq $script:FailPublishTag) {
                Write-Error 'The label could not be published.'
                return
            }
            if ($cmdlet -eq 'Get-ComplianceTag') { return $(if ($cmdlet -ne $script:NoPayloadCmdlet) { $script:Labels }) }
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
        @{ Lookup = 'Get-ComplianceTag' }
    ) {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = @('Contracts', 'Public') }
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

    It 'publishes the template label beside a label the tenant already publishes, and keeps that one' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = 'Contracts' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $RuleWrites = $script:Calls.Where({ $_.Cmdlet -like '*-RetentionComplianceRule' -and $_.Cmdlet -notlike 'Get-*' })
        $RuleWrites.Count | Should -Be 1
        $RuleWrites[0].Cmdlet | Should -Be 'New-RetentionComplianceRule'
        $RuleWrites[0].Params['PublishComplianceTag'] | Should -Be 'Contracts'
        $Result | Should -BeLike "*Created rule for label 'Contracts'."
    }

    It 'creates one publish rule per label of a template that publishes several' {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; PublishComplianceTag = @('Contracts', 'Public'); RetentionComplianceAction = 'Delete' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $NewRules = $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' })
        $NewRules.Count | Should -Be 2
        @($NewRules.ForEach({ $_.Params['PublishComplianceTag'] })) | Should -Be @('Contracts', 'Public')
        @($NewRules[1].Params.Keys | Sort-Object) | Should -Be @('Policy', 'PublishComplianceTag', 'RetentionComplianceAction')
        $Result | Should -BeLike "*Created rule for label 'Contracts'. Created rule for label 'Public'."
    }

    It 'creates only the publish rule a tenant is missing and updates none' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'ctptr-cda4ad5c'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = @('Contracts', 'Public'); RetentionComplianceAction = 'Delete' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $RuleWrites = $script:Calls.Where({ $_.Cmdlet -like '*-RetentionComplianceRule' -and $_.Cmdlet -notlike 'Get-*' })
        $RuleWrites.Count | Should -Be 1
        $RuleWrites[0].Cmdlet | Should -Be 'New-RetentionComplianceRule'
        $RuleWrites[0].Params['PublishComplianceTag'] | Should -Be 'Public'
        $Result | Should -BeLike "*Rule 'ctptr-cda4ad5c' has nothing to update. Created rule for label 'Public'."
    }

    It 'matches a label whose name ends in an invisible character as -eq does, and publishes it once' {
        $LabelName = "Contracts$([char]0x200B)"
        $script:Labels = @([PSCustomObject]@{ Name = $LabelName; Guid = '6d4a7515-ed5e-4784-b093-2728dd6234a4' })
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'ctptr-cda4ad5c'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = "6d4a7515-ed5e-4784-b093-2728dd6234a4,$LabelName" })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = 'Contracts' }

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $script:Calls.Where({ $_.Cmdlet -like '*-RetentionComplianceRule' -and $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        $Result | Should -BeLike "*Rule 'ctptr-cda4ad5c' has nothing to update."
    }

    It 'still creates the other publish rules when Microsoft refuses one, then reports the refusal' {
        $script:FailCmdlet = 'New-RetentionComplianceRule'
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = @('Contracts', 'Public') }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } |
            Should -Throw "*Could not deploy its retention rule for label 'Contracts': The policy is being deployed. Could not deploy its retention rule for label 'Public': The policy is being deployed."
        $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' }).Count | Should -Be 2
    }

    It 'reports a publish rule that fails without throwing, and still creates the next one' {
        $script:FailPublishTag = 'Contracts'
        $ErrorActionPreference = 'Continue'
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = @('Contracts', 'Public') }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } |
            Should -Throw "*Could not deploy its retention rule for label 'Contracts': The label could not be published. Created rule for label 'Public'."
        $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionComplianceRule' }).Count | Should -Be 2
    }

    It 'sends no writes when a publish template meets a policy whose rule does not publish a label' {
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' })
        $script:Rules = @([PSCustomObject]@{ Name = 'Portal Rule'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RetentionDuration = '30' })
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = 'Contracts' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' } |
            Should -Throw "*has rule 'Portal Rule', which does not publish a label*"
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
                @($Call.Cmdlet; foreach ($Key in ($Call.Params.Keys | Sort-Object)) { "$Key=$(@($Call.Params[$Key]) -join '|')" }) -join ' '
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

    It 'never sends Preservation Lock without the confirmation (<Cmdlet>, template holds <Held>)' -ForEach @(
        @{ Cmdlet = 'New-RetentionCompliancePolicy'; Held = $true }
        @{ Cmdlet = 'Set-RetentionCompliancePolicy'; Held = 'True' }
        @{ Cmdlet = 'New-RetentionCompliancePolicy'; Held = $false }
        @{ Cmdlet = 'Set-RetentionCompliancePolicy'; Held = $false }
    ) {
        if ($Cmdlet -like 'Set-*') { $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' }) }
        $Template = & $script:NewTemplate
        $Template.RestrictiveRetention = $Held

        $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $script:Calls.Where({ $_.Cmdlet -eq $Cmdlet })[0].Params.ContainsKey('RestrictiveRetention') | Should -BeFalse
    }

    It 'says when the template holds Preservation Lock and it was not applied' {
        $Template = & $script:NewTemplate
        $Template.RestrictiveRetention = $true

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test'

        $Result | Should -Be "Created retention compliance policy 'Main Retention Policy' in $($script:Tenant). Created rule 'Main Retention Policy'. The template has Preservation Lock set, but it was not applied. To apply it, deploy from Deploy Retention Policy with Apply Preservation Lock (permanent) turned on."
    }

    It 'applies Preservation Lock to a new policy as its own last call, after the policy and its rule' {
        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock

        $script:Calls.Where({ $_.Cmdlet -eq 'New-RetentionCompliancePolicy' })[0].Params.ContainsKey('RestrictiveRetention') | Should -BeFalse
        $script:Calls[-3].Cmdlet | Should -Be 'New-RetentionComplianceRule'
        $Lock = $script:Calls[-2]
        $Lock.Cmdlet | Should -Be 'Set-RetentionCompliancePolicy'
        $Lock.Params.Count | Should -Be 2
        $Lock.Params['Identity'] | Should -Be 'Main Retention Policy'
        $Lock.Params['RestrictiveRetention'] | Should -BeOfType [bool]
        $Lock.Params['RestrictiveRetention'] | Should -BeTrue
        $Result | Should -BeLike "*Created rule 'Main Retention Policy'. Preservation Lock applied. Nobody can disable or delete this policy, remove locations or make it less restrictive."
    }

    It 'does not apply Preservation Lock when the rule could not be deployed' {
        $script:FailCmdlet = 'New-RetentionComplianceRule'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Preservation Lock was not applied, because the deployment did not complete.'
        $script:Calls.Where({ $_.Params -and $_.Params.ContainsKey('RestrictiveRetention') }).Count | Should -Be 0
    }

    It 'refuses a confirmed deploy of a new label policy before any write (<Field>)' -ForEach @(
        @{ Field = 'ApplyComplianceTag' }
        @{ Field = 'PublishComplianceTag' }
    ) {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ $Field = 'Contracts' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock } |
            Should -Throw '*To deploy a new retention label policy, turn off Apply Preservation Lock (permanent).*' -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'refuses a confirmed deploy of a new policy that publishes several labels before any write' {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = @('Contracts', 'Public'); RetentionComplianceAction = 'Delete' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock } |
            Should -Throw '*To deploy a new retention label policy, turn off Apply Preservation Lock (permanent).*' -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'decides a new policy is a label policy from the template labels only' {
        Set-Variable -Name 'LabelName' -Value 'Contracts'

        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock

        $Result | Should -BeLike '*Preservation Lock applied.*'
        $script:Calls.Where({ $_.Params -and $_.Params.ContainsKey('RestrictiveRetention') }).Count | Should -Be 1
    }

    It 'refuses a confirmed deployment without retention rule settings (<Case>)' -ForEach @(
        @{ Case = 'missing rule'; Json = '{"name":"Main Retention Policy","ExchangeLocation":"All"}' }
        @{ Case = 'empty rule'; Json = '{"name":"Main Retention Policy","ExchangeLocation":"All","RuleParams":{}}' }
        @{ Case = 'rule name only'; Json = '{"name":"Main Retention Policy","ExchangeLocation":"All","RuleParams":{"Name":"Portal Rule"}}' }
    ) {
        $Template = $Json | ConvertFrom-Json
        Mock Write-LogMessage {}

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock } |
            Should -Throw '*Add the retention rule settings to the policy JSON*'
        Should -Invoke New-ExoRequest -Times 0 -Exactly
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' -and $tenant -eq $script:Tenant }
    }

    It 'deploys a policy without a rule when no lock was requested' {
        $Template = '{"name":"Main Retention Policy","ExchangeLocation":"All"}' | ConvertFrom-Json

        Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' |
            Should -Be "Created retention compliance policy 'Main Retention Policy' in $($script:Tenant)."
        $script:Calls[-1].Cmdlet | Should -Be 'New-RetentionCompliancePolicy'
    }

    It 'does not apply Preservation Lock after a non-terminating error from <Cmdlet>' -ForEach @(
        @{ Cmdlet = 'New-RetentionCompliancePolicy' }
        @{ Cmdlet = 'New-RetentionComplianceRule' }
    ) {
        $ErrorActionPreference = 'Continue'
        $script:NonTerminatingFailure = $Cmdlet

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Failed to get the Compliance URL.*Preservation Lock was not applied, because the deployment did not complete.'
        $script:Calls.Where({ $_.Params -and $_.Params.ContainsKey('RestrictiveRetention') }).Count | Should -Be 0
    }

    It 'reports a Preservation Lock that Purview refuses as a failure' {
        $script:FailCmdlet = 'Set-RetentionCompliancePolicy'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw "*Created rule 'Main Retention Policy'. Preservation Lock was not applied: The policy is being deployed."
    }

    It 'reports a non-terminating lock error as a failure' {
        $ErrorActionPreference = 'Continue'
        $script:NonTerminatingFailure = 'Set-RetentionCompliancePolicy'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Preservation Lock was not applied: Failed to get the Compliance URL.'
    }
    It 'tells a lock Microsoft defers until distribution apart from a failed one, on a new policy' {
        $script:FailCmdlet = 'Set-RetentionCompliancePolicy'
        $script:FailMessage = "|Microsoft.Exchange.Management.UnifiedPolicy.PolicyLockConflictException|Previous changes to the policy '1cca62a0-9411-4202-88e6-227638db6c6a' are being deployed. Once deployed, additional actions can be performed."
        Mock Write-LogMessage {}

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw "Created retention compliance policy 'Main Retention Policy' in $($script:Tenant). Created rule 'Main Retention Policy'. Preservation Lock was not applied yet: Microsoft applies it only after the policy has finished distributing. When it has, deploy again with Apply Preservation Lock (permanent) turned on. CIPP will check the existing policy and rule before requesting the lock."
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' }
    }

    It 'reads a new policy back by name after the lock (<Case>)' -ForEach @(
        @{ Case = 'deployment error, read locked'; Answer = 'deployment'; Takes = $true; Sev = 'Info'; Text = "Created retention compliance policy 'Main Retention Policy' in target.onmicrosoft.com. Created rule 'Main Retention Policy'. Preservation Lock applied. Nobody can disable or delete this policy, remove locations or make it less restrictive. Microsoft reported an error while applying it, and the policy was read back as locked." }
        @{ Case = 'accepted, read not locked'; Answer = $null; Takes = $false; Sev = 'Error'; Text = "Created retention compliance policy 'Main Retention Policy' in target.onmicrosoft.com. Created rule 'Main Retention Policy'. Preservation Lock was not applied: Microsoft accepted the request, but the policy read back afterwards is not locked." }
    ) {
        $ErrorActionPreference = 'Continue'
        $script:LockTakes = $Takes
        if ($Answer) {
            $script:FailCmdlet = 'Set-RetentionCompliancePolicy'
            $script:FailMessage = "|Microsoft.Exchange.Management.UnifiedPolicy.PolicyDeploymentException|Policy '1cca62a0-9411-4202-88e6-227638db6c6a' failed to be deployed.Please close the current PowerShell session and open a new session using Connect-IPPSSession with the -EnableSearchOnlySession flag. This requires using ExchangeOnlineManagement v3.9.0 or higher."
        }
        Mock Write-LogMessage {}

        $Deploy = { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock }
        if ($Sev -eq 'Info') {
            & $Deploy | Should -Be $Text
        } else {
            $Deploy | Should -Throw $Text
        }

        $script:Calls[-1].Cmdlet | Should -Be 'Get-RetentionCompliancePolicy'
        $script:Calls[-2].Params['RestrictiveRetention'] | Should -BeTrue
        $script:Calls[-1].Params['Identity'] | Should -Be 'Main Retention Policy'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq $Sev }
    }

    It 'cannot confirm a new lock when the identity read returns more than one policy' {
        $script:FailCmdlet = 'Set-RetentionCompliancePolicy'
        Mock New-ExoRequest {
            [PSCustomObject]@{ Name = 'Other Retention Policy'; Guid = 'a705c7a0-2179-4385-ae80-b1711b8c0f67'; RestrictiveRetention = $true }
            [PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RestrictiveRetention = $false }
        } -ParameterFilter { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.Identity }
        Mock Write-LogMessage {}

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Could not confirm Preservation Lock.*Microsoft did not return the requested retention policy.'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.Identity -eq 'Main Retention Policy' }
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }

    It 'confirms a new lock when the policy name contains a tenant variable' {
        $Template = & $script:NewTemplate
        $Template.name = 'Main Retention Policy for %defaultdomain%'
        Mock New-ExoRequest {
            [PSCustomObject]@{ Name = 'Main Retention Policy for target.onmicrosoft.com'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RestrictiveRetention = $true }
        } -ParameterFilter { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.Identity }

        Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock |
            Should -BeLike '*Preservation Lock applied.*'
    }

    It 'stops a confirmed deploy before any write when the policy read fails (<Failure>)' -ForEach @(
        @{ Failure = 'terminating' }
        @{ Failure = 'non-terminating' }
        @{ Failure = 'warning-only response' }
    ) {
        switch ($Failure) {
            'terminating' { $script:FailCmdlet = 'Get-RetentionCompliancePolicy' }
            'non-terminating' {
                $ErrorActionPreference = 'Continue'
                $script:NonTerminatingFailure = 'Get-RetentionCompliancePolicy'
            }
            'warning-only response' { $script:Policies = @('Microsoft returned an admin API warning') }
        }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Could not check retention compliance policy*'
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }
}

Describe 'Set-CIPPRetentionCompliancePolicy Preservation Lock on an existing policy' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Policies = @([PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RestrictiveRetention = $false; Enabled = $true })
        $script:Rules = @(
            [PSCustomObject]@{ Name = 'Other Rule'; Policy = 'a705c7a0-2179-4385-ae80-b1711b8c0f67'; RetentionDuration = '1'; RetentionComplianceAction = 'Delete'; ExpirationDateOption = '' }
            [PSCustomObject]@{ Name = 'Portal Rule'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RetentionDuration = '2555'; RetentionComplianceAction = 'Keep'; ExpirationDateOption = 'ModificationAgeInDays' }
        )
        $script:Labels = @([PSCustomObject]@{ Name = 'Contracts'; Guid = '6d4a7515-ed5e-4784-b093-2728dd6234a4' })
        $script:FailCmdlet = $null
        $script:NoPayloadCmdlet = $null
        $script:NonTerminatingFailure = $null
        $script:FailMessage = 'The policy is being deployed.'
        $script:LockTakes = $null
        $script:LockApplied = $false
        $script:ReadBack = $null
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.Identity) {
                switch ($script:ReadBack) {
                    'fails' { throw 'The read timed out.' }
                    'non-terminating' { Write-Error 'Failed to get the Compliance URL.'; return }
                    'empty' { return }
                }
                return [PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RestrictiveRetention = $script:LockApplied; Enabled = $true }
            }
            if ($cmdParams.RestrictiveRetention) { $script:LockApplied = $script:LockTakes ?? ($cmdlet -notin @($script:FailCmdlet, $script:NonTerminatingFailure)) }
            if ($cmdlet -eq $script:NonTerminatingFailure) {
                Write-Error 'Failed to get the Compliance URL.'
                return
            }
            if ($cmdlet -eq $script:FailCmdlet) { throw $script:FailMessage }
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

    It 'sends only the lock when the rule in the tenant matches the template, and says what is now permanent' {
        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock

        $Writes = $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' })
        $Writes.Count | Should -Be 1
        $Writes[0].Cmdlet | Should -Be 'Set-RetentionCompliancePolicy'
        $Writes[0].Params.Count | Should -Be 2
        $Writes[0].Params['Identity'] | Should -Be '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'
        $Writes[0].Params['RestrictiveRetention'] | Should -BeTrue
        $Result | Should -Be "Found retention compliance policy 'Main Retention Policy' in $($script:Tenant). Preservation Lock applied without changing its settings or locations. Now locked: content is kept for 2555 days, counted from when it was last modified. Nobody can disable or delete this policy, remove locations or make it less restrictive."
    }

    It 'describes the permanent rule in plain words (<Action> <Duration>)' -ForEach @(
        @{ Action = 'KeepAndDelete'; Duration = '1'; Option = 'CreationAgeInDays'; Text = 'content is kept for 1 day, counted from when it was created, then deleted' }
        @{ Action = 'Delete'; Duration = '30'; Option = ''; Text = 'content is deleted once it is older than 30 days' }
        @{ Action = 'Keep'; Duration = 'Unlimited'; Option = ''; Text = 'content is kept with no end date' }
        @{ Action = 'Keep'; Duration = $null; Option = ''; Text = "the retention rule 'Portal Rule' as it is in the tenant" }
    ) {
        $script:Rules = @([PSCustomObject]@{ Name = 'Portal Rule'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RetentionDuration = $Duration; RetentionComplianceAction = $Action; ExpirationDateOption = $Option })
        $Template = & $script:NewTemplate
        $Template.RuleParams.RetentionDuration = $Duration
        $Template.RuleParams.RetentionComplianceAction = $Action
        $Template.RuleParams.ExpirationDateOption = $Option

        Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock |
            Should -BeLike "*Now locked: $Text. Nobody*"
    }

    It 'refuses before any write when the tenant rule differs from the template (<Field>)' -ForEach @(
        @{ Field = 'RetentionDuration'; Live = '365'; Text = "RetentionDuration is '365' in the tenant and '2555' in the template" }
        @{ Field = 'RetentionComplianceAction'; Live = 'KeepAndDelete'; Text = "RetentionComplianceAction is 'KeepAndDelete' in the tenant and 'Keep' in the template" }
        @{ Field = 'ExpirationDateOption'; Live = ''; Text = "ExpirationDateOption is '' in the tenant and 'ModificationAgeInDays' in the template" }
    ) {
        $script:Rules[1].$Field = $Live
        Mock Write-LogMessage {}

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw "Preservation Lock was not applied to retention compliance policy 'Main Retention Policy' in $($script:Tenant), and nothing was changed. The policy in the tenant differs from the template: $Text. To lock it, change the template to match the tenant, or deploy the template without Preservation Lock and wait until the policy has finished distributing. Then deploy again with Apply Preservation Lock (permanent) turned on." -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' -and $tenant -eq $script:Tenant }
    }

    It 'compares the rule settings as text, ignoring case and number types' {
        $Template = & $script:NewTemplate
        $Template.RuleParams.RetentionDuration = 2555
        $Template.RuleParams.RetentionComplianceAction = 'keep'

        $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock

        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 1
    }

    It 'refuses to lock a live policy that is disabled when the template enables it' {
        $script:Policies[0].Enabled = $false

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw "*Enabled is 'False' in the tenant and 'True' in the template*" -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'refuses to lock a rule with a different <Field> even when period and action match' -ForEach @(
        @{ Field = 'ContentMatchQuery'; Live = 'subject:invoices'; Requested = 'subject:contracts' }
        @{ Field = 'ApplyComplianceTag'; Live = 'Seven years'; Requested = 'One year' }
        @{ Field = 'ContentDateFrom'; Live = '2025-01-01'; Requested = '2026-01-01' }
        @{ Field = 'ContentDateTo'; Live = '2025-01-01'; Requested = '2026-01-01' }
    ) {
        $Template = & $script:NewTemplate
        $Template.RuleParams | Add-Member -NotePropertyName $Field -NotePropertyValue $Requested
        $script:Rules[1] | Add-Member -NotePropertyName $Field -NotePropertyValue $Live
        $script:Labels = @([PSCustomObject]@{ Name = $Requested; Guid = 'c2552c00-4837-4a25-9c1c-f46e54d767af' })

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock } |
            Should -Throw "*$Field is '$Live' in the tenant and '$Requested' in the template*" -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'refuses a lock on an existing label policy and sends nothing (<Field>, template holds <Form>)' -ForEach @(
        @{ Field = 'PublishComplianceTag'; Form = 'Contracts'; Live = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts' }
        @{ Field = 'PublishComplianceTag'; Form = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts'; Live = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts' }
        @{ Field = 'ApplyComplianceTag'; Form = 'Contracts'; Live = '6d4a7515-ed5e-4784-b093-2728dd6234a4' }
        @{ Field = 'ApplyComplianceTag'; Form = '6d4a7515-ed5e-4784-b093-2728dd6234a4'; Live = '6d4a7515-ed5e-4784-b093-2728dd6234a4' }
    ) {
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ $Field = $Form }
        $script:Rules[1] | Add-Member -NotePropertyName $Field -NotePropertyValue $Live

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock } |
            Should -Throw "Preservation Lock was not applied to retention compliance policy 'Main Retention Policy' in $($script:Tenant), and nothing was changed. The policy in the tenant differs from the template: $Field is '$Live' in the tenant and 'Contracts' in the template.*" -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'refuses a lock on an existing policy that publishes every label of a several-label template and sends nothing' {
        $script:Labels = @(
            [PSCustomObject]@{ Name = 'Contracts'; Guid = '6d4a7515-ed5e-4784-b093-2728dd6234a4' }
            [PSCustomObject]@{ Name = 'Public'; Guid = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11' }
        )
        $script:Rules = @(
            [PSCustomObject]@{ Name = 'ctptr-cda4ad5c'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts'; RetentionComplianceAction = 'Delete' }
            [PSCustomObject]@{ Name = 'ctptr-cda4ad5b'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; PublishComplianceTag = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public'; RetentionComplianceAction = 'Delete' }
        )
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = @('Contracts', 'Public'); RetentionComplianceAction = 'Delete' }

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock } |
            Should -Throw "Preservation Lock was not applied to retention compliance policy 'Main Retention Policy' in $($script:Tenant), and nothing was changed. The policy in the tenant differs from the template: PublishComplianceTag is '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts' in the tenant and 'Contracts', 'Public' in the template.*" -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'sends no lock when the label checks refuse (<Refusal>)' -ForEach @(
        @{ Refusal = 'label not in the tenant, new policy'; New = $true; Rule = @{ ApplyComplianceTag = 'Missing label' }; Live = $null; NoPayload = $null; Text = "*Retention label 'Missing label' was not found*" }
        @{ Refusal = 'label not in the tenant, existing policy'; New = $false; Rule = @{ ApplyComplianceTag = 'Missing label' }; Live = $null; NoPayload = $null; Text = "*Retention label 'Missing label' was not found*" }
        @{ Refusal = 'policy does not publish the label'; New = $false; Rule = @{ PublishComplianceTag = 'Contracts' }; Live = 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public'; NoPayload = $null; Text = "*PublishComplianceTag is 'b2a4e0c1-0a5e-4c1f-8f43-5d0f9e7a1c11,Public' in the tenant and 'Contracts' in the template*" }
        @{ Refusal = 'rule publishes a label the template does not name'; New = $false; Rule = $null; Live = '6d4a7515-ed5e-4784-b093-2728dd6234a4,Contracts'; NoPayload = $null; Text = '*publishes a retention label and cannot be updated*' }
        @{ Refusal = 'applied label with a date range, new policy'; New = $true; Rule = @{ ApplyComplianceTag = 'Contracts'; ContentDateFrom = '2020-01-01T00:00:00'; ContentDateTo = '2021-01-01T00:00:00' }; Live = $null; NoPayload = $null; Text = 'Nothing was deployed to*date range*' }
        @{ Refusal = 'applied label with a date range, existing policy'; New = $false; Rule = @{ ApplyComplianceTag = 'Contracts'; ContentDateFrom = '2020-01-01T00:00:00'; ContentDateTo = '2021-01-01T00:00:00' }; Live = $null; NoPayload = $null; Text = 'Nothing was deployed to*date range*' }
        @{ Refusal = 'policy list without a payload'; New = $false; Rule = $null; Live = $null; NoPayload = 'Get-RetentionCompliancePolicy'; Text = '*Purview did not return a retention policy list.' }
        @{ Refusal = 'rule list without a payload'; New = $false; Rule = $null; Live = $null; NoPayload = 'Get-RetentionComplianceRule'; Text = '*Purview did not return a retention rule list.' }
    ) {
        $Template = & $script:NewTemplate
        if ($Rule) { $Template.RuleParams = [PSCustomObject]$Rule }
        if ($New) { $script:Policies = @() }
        if ($Live) { $script:Rules[1] | Add-Member -NotePropertyName PublishComplianceTag -NotePropertyValue $Live }
        $script:NoPayloadCmdlet = $NoPayload

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock } |
            Should -Throw $Text
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        $script:Calls.Where({ $_.Params -and $_.Params.ContainsKey('RestrictiveRetention') }).Count | Should -Be 0
    }

    It 'reports a non-terminating rule read error without treating it as a missing rule' {
        $ErrorActionPreference = 'Continue'
        $script:NonTerminatingFailure = 'Get-RetentionComplianceRule'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Could not check retention compliance policy*Failed to get the Compliance URL.'
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'reports an admin API warning from the rule read without treating it as a missing rule' {
        $script:Rules = @('Microsoft returned an admin API warning')

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Could not check retention compliance policy*'
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'refuses before any write when the policy has no retention rule' {
        $script:Rules = @($script:Rules[0])
        Mock Write-LogMessage {}

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw "Preservation Lock was not applied to retention compliance policy 'Main Retention Policy' in $($script:Tenant), and nothing was changed. The policy has no retention rule in the tenant. To add it, deploy the template without Preservation Lock and wait until the policy has finished distributing. Then deploy again with Apply Preservation Lock (permanent) turned on." -ExceptionType ([System.ArgumentException])
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' -and $tenant -eq $script:Tenant }
    }

    It 'refuses before any write when the rules cannot be read' {
        $script:FailCmdlet = 'Get-RetentionComplianceRule'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw "Could not check retention compliance policy 'Main Retention Policy' in $($script:Tenant): The policy is being deployed."
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'sends nothing for a policy that already has Preservation Lock' {
        $script:Policies[0].RestrictiveRetention = $true

        Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock |
            Should -Be "Retention compliance policy 'Main Retention Policy' in $($script:Tenant) already has Preservation Lock. Nothing was changed."
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        @($script:Calls.Cmdlet) | Should -Be @('Get-RetentionCompliancePolicy')
    }

    It 'answers a locked policy before any rule or label read, even for a label template' {
        $script:Policies[0].RestrictiveRetention = $true
        $Template = & $script:NewTemplate
        $Template.RuleParams = [PSCustomObject]@{ PublishComplianceTag = 'Missing label' }

        Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock |
            Should -Be "Retention compliance policy 'Main Retention Policy' in $($script:Tenant) already has Preservation Lock. Nothing was changed."
        @($script:Calls.Cmdlet) | Should -Be @('Get-RetentionCompliancePolicy')
    }

    It 'reports a refused update of a locked policy as a failure when no lock was asked for' {
        $script:Policies[0].RestrictiveRetention = $true
        $script:FailCmdlet = 'Set-RetentionComplianceRule'
        $script:FailMessage = 'The retention duration of a policy with Preservation Lock cannot be reduced.'

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' } |
            Should -Throw "Updated retention compliance policy 'Main Retention Policy' in $($script:Tenant). Could not deploy its retention rule 'Main Retention Policy': The retention duration of a policy with Preservation Lock cannot be reduced."
        $script:Calls.Where({ $_.Cmdlet -eq 'Set-RetentionCompliancePolicy' })[0].Params.ContainsKey('RestrictiveRetention') | Should -BeFalse
    }

    It 'still updates the policy and its rule when no lock was asked for' {
        $Result = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test'

        $Result | Should -Be "Updated retention compliance policy 'Main Retention Policy' in $($script:Tenant). Updated rule 'Portal Rule'."
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Cmdlet | Should -Be @('Set-RetentionCompliancePolicy', 'Set-RetentionComplianceRule')
    }

    It 'tells a lock Microsoft defers until distribution apart from a failed one, on an existing policy (<Case>)' -ForEach @(
        @{ Case = 'conflict'; Message = "|Microsoft.Exchange.Management.UnifiedPolicy.PolicyLockConflictException|Previous changes to the policy are being deployed."; Text = '*in target.onmicrosoft.com. Preservation Lock was not applied yet: Microsoft applies it only after the policy has finished distributing.*' }
        @{ Case = 'other'; Message = 'Access denied.'; Text = '*in target.onmicrosoft.com. Preservation Lock was not applied: Access denied.' }
    ) {
        $script:FailCmdlet = 'Set-RetentionCompliancePolicy'
        $script:FailMessage = $Message

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw $Text
        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 1
    }

    It 'reads the policy back after the lock and reports what it holds (<Case>)' -ForEach @(
        @{ Case = 'deployment error, read locked'; Answer = 'deployment'; Takes = $true; ReadBack = $null; Sev = 'Info'; Text = "Found retention compliance policy 'Main Retention Policy' in target.onmicrosoft.com. Preservation Lock applied without changing its settings or locations. Now locked: content is kept for 2555 days, counted from when it was last modified. Nobody can disable or delete this policy, remove locations or make it less restrictive. Microsoft reported an error while applying it, and the policy was read back as locked." }
        @{ Case = 'conflict, read not locked'; Answer = 'conflict'; Takes = $false; ReadBack = $null; Sev = 'Warning'; Text = '*Preservation Lock was not applied yet: Microsoft applies it only after the policy has finished distributing.*' }
        @{ Case = 'accepted, read locked'; Answer = $null; Takes = $true; ReadBack = $null; Sev = 'Info'; Text = '*Nobody can disable or delete this policy, remove locations or make it less restrictive.' }
        @{ Case = 'accepted, read not locked'; Answer = $null; Takes = $false; ReadBack = $null; Sev = 'Error'; Text = "Found retention compliance policy 'Main Retention Policy' in target.onmicrosoft.com. Preservation Lock was not applied: Microsoft accepted the request, but the policy read back afterwards is not locked." }
        @{ Case = 'deployment error, read fails'; Answer = 'deployment'; Takes = $true; ReadBack = 'fails'; Sev = 'Error'; Text = "*Could not confirm Preservation Lock. Check the policy in Purview before retrying. |Microsoft.Exchange.Management.UnifiedPolicy.PolicyDeploymentException|Policy '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' failed to be deployed.* Reading the policy back failed: The read timed out." }
        @{ Case = 'accepted, read non-terminating error'; Answer = $null; Takes = $true; ReadBack = 'non-terminating'; Sev = 'Error'; Text = '*. Could not confirm Preservation Lock. Check the policy in Purview before retrying. Reading the policy back failed: Failed to get the Compliance URL.' }
        @{ Case = 'accepted, read returns nothing'; Answer = $null; Takes = $true; ReadBack = 'empty'; Sev = 'Error'; Text = '*. Could not confirm Preservation Lock. Check the policy in Purview before retrying. Reading the policy back failed: Microsoft returned no retention policy.' }
    ) {
        $ErrorActionPreference = 'Continue'
        $script:LockTakes = $Takes
        $script:ReadBack = $ReadBack
        switch ($Answer) {
            'deployment' {
                $script:FailCmdlet = 'Set-RetentionCompliancePolicy'
                $script:FailMessage = "|Microsoft.Exchange.Management.UnifiedPolicy.PolicyDeploymentException|Policy '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' failed to be deployed.Please close the current PowerShell session and open a new session using Connect-IPPSSession with the -EnableSearchOnlySession flag. This requires using ExchangeOnlineManagement v3.9.0 or higher."
            }
            'conflict' {
                $script:FailCmdlet = 'Set-RetentionCompliancePolicy'
                $script:FailMessage = "|Microsoft.Exchange.Management.UnifiedPolicy.PolicyLockConflictException|Previous changes to the policy '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' are being deployed. Once deployed, additional actions can be performed. Please refer to 'https://go.microsoft.com/fwlink/?linkid=2225070' to learn more."
            }
        }
        Mock Write-LogMessage {}

        $Deploy = { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -Headers 'headers' -PreservationLock }
        if ($Sev -eq 'Info') {
            & $Deploy | Should -BeLike $Text
        } else {
            $Deploy | Should -Throw $Text
        }

        $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 1
        $script:Calls[-1].Cmdlet | Should -Be 'Get-RetentionCompliancePolicy'
        $script:Calls[-2].Params['RestrictiveRetention'] | Should -BeTrue
        $script:Calls[-1].Params['Identity'] | Should -Be '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'
        Should -Invoke Write-LogMessage -Times 1 -Exactly
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq $Sev -and $headers -eq 'headers' -and $tenant -eq 'target.onmicrosoft.com' }
        if ($Answer -eq 'deployment' -and -not $ReadBack) {
            Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $LogData.NormalizedError -like '*PolicyDeploymentException*' }
        }
    }

    It 'cannot confirm an existing lock from a policy with the same name and a different GUID' {
        $script:FailCmdlet = 'Set-RetentionCompliancePolicy'
        Mock New-ExoRequest {
            [PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = 'a705c7a0-2179-4385-ae80-b1711b8c0f67'; RestrictiveRetention = $true }
        } -ParameterFilter { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.Identity }
        Mock Write-LogMessage {}

        { Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template (& $script:NewTemplate) -APIName 'Test' -PreservationLock } |
            Should -Throw '*Could not confirm Preservation Lock.*Microsoft did not return the requested retention policy.'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.Identity -eq '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae' }
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }
}

Describe 'Set-CIPPRetentionCompliancePolicy sends RestrictiveRetention only in the lock request' {
    It 'in every path (<Case>)' -ForEach @(
        @{ Case = 'new, no lock asked, template holds it'; Exists = $false; Locked = $false; Lock = $false; Fail = $null }
        @{ Case = 'existing, no lock asked, template holds it'; Exists = $true; Locked = $false; Lock = $false; Fail = $null }
        @{ Case = 'locked, no lock asked'; Exists = $true; Locked = $true; Lock = $false; Fail = $null }
        @{ Case = 'new, lock asked'; Exists = $false; Locked = $false; Lock = $true; Fail = $null }
        @{ Case = 'new, lock deferred'; Exists = $false; Locked = $false; Lock = $true; Fail = 'conflict' }
        @{ Case = 'new, rule failed'; Exists = $false; Locked = $false; Lock = $true; Fail = 'New-RetentionComplianceRule' }
        @{ Case = 'existing, lock asked'; Exists = $true; Locked = $false; Lock = $true; Fail = $null }
        @{ Case = 'existing, lock deferred'; Exists = $true; Locked = $false; Lock = $true; Fail = 'conflict' }
        @{ Case = 'locked, lock asked'; Exists = $true; Locked = $true; Lock = $true; Fail = $null }
    ) {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Exists = $Exists
        $script:Locked = $Locked
        $script:Fail = $Fail
        Mock New-ExoRequest {
            $script:Calls.Add(@{ Cmdlet = $cmdlet; Params = $cmdParams })
            if ($cmdlet -eq $script:Fail) { throw 'Refused.' }
            if ($script:Fail -eq 'conflict' -and $cmdParams.RestrictiveRetention) { throw '|Microsoft.Exchange.Management.UnifiedPolicy.PolicyLockConflictException|Previous changes are being deployed.' }
            $Rows = @(
                if ($cmdlet -eq 'Get-RetentionCompliancePolicy' -and $script:Exists) { [PSCustomObject]@{ Name = 'Main Retention Policy'; Guid = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RestrictiveRetention = $script:Locked; Enabled = $true } }
                if ($cmdlet -eq 'Get-RetentionComplianceRule' -and $script:Exists) { [PSCustomObject]@{ Name = 'Portal Rule'; Policy = '39aaeafc-4a55-4bd0-ac94-31e2bcdf83ae'; RetentionDuration = '2555'; RetentionComplianceAction = 'Keep'; ExpirationDateOption = 'ModificationAgeInDays' } }
            )
            if ($StreamPages) { return [PSCustomObject]@{ Value = $Rows } }
            return $Rows
        }
        $Template = & $script:NewTemplate
        $Template.RestrictiveRetention = $true

        try { $null = Set-CIPPRetentionCompliancePolicy -TenantFilter $script:Tenant -Template $Template -APIName 'Test' -PreservationLock:$Lock } catch { $null = $_ }

        $Carrying = $script:Calls.Where({ $_.Params -and $_.Params.ContainsKey('RestrictiveRetention') })
        $Expected = if ($Lock -and -not $Locked -and $Fail -ne 'New-RetentionComplianceRule') { 1 } else { 0 }
        $Carrying.Count | Should -Be $Expected
        if ($Expected) {
            $script:Calls.Where({ $_.Cmdlet -notlike 'Get-*' })[-1] | Should -Be $Carrying[0]
            $Carrying[0].Cmdlet | Should -Be 'Set-RetentionCompliancePolicy'
            @($Carrying[0].Params.Keys | Sort-Object) | Should -Be @('Identity', 'RestrictiveRetention')
        }
    }
}
