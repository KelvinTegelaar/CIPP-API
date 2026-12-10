# Pester tests for Invoke-ListSensitivityLabelPolicy

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Path = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-SensitivityLabel'

    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Get-NormalizedError { param($Message) $Message }
    function New-ExoRequest {
        [CmdletBinding()]
        param($tenantid, $cmdlet, [switch]$Compliance)
        if ($cmdlet -eq $script:FailCmdlet -and $script:ReadMode -eq 'Throw') { throw 'The request was refused by Microsoft.' }
        if ($cmdlet -eq $script:FailCmdlet -and $script:ReadMode -eq 'WriteError') { Write-Error 'Failed to get the Compliance URL for contoso.onmicrosoft.com, invalid URL - check the Anchor and try again.'; return }
        if ($cmdlet -eq 'Get-Label') { $script:Labels } else { $script:Policies }
    }

    . (Join-Path $Path 'Invoke-ListSensitivityLabelPolicy.ps1')
    $script:Fixture = Get-Content (Join-Path $PSScriptRoot 'Fixtures/SensitivityLabelReads.json') -Raw | ConvertFrom-Json

    function Get-Rows {
        $Request = [pscustomobject]@{ Query = [pscustomobject]@{ tenantFilter = 'contoso.onmicrosoft.com' } }
        $script:Response = Invoke-ListSensitivityLabelPolicy -Request $Request -TriggerMetadata $null
        $Rows = @{}
        foreach ($Row in $script:Response.Body) { if ($Row.Name) { $Rows[$Row.Name] = $Row } }
        $Rows
    }
    function New-Policy([hashtable]$Fields) {
        $Policy = [ordered]@{ Name = 'Policy'; Guid = 'pppppppp-0000-0000-0000-000000000001'; Labels = @(); DistributionSyncStatus = 'Success'; Mode = 'Enforce' }
        foreach ($Key in $Fields.Keys) { $Policy[$Key] = $Fields[$Key] }
        [pscustomobject]$Policy
    }
}

Describe 'Invoke-ListSensitivityLabelPolicy' {
    BeforeEach {
        $script:ReadMode = 'Ok'
        $script:FailCmdlet = $null
        $script:Labels = @(
            [pscustomobject]@{ DisplayName = 'Public'; Name = 'Public'; Guid = '10000000-0000-0000-0000-000000000000'; ImmutableId = '10000000-0000-0000-0000-000000000000'; Priority = 0 }
            [pscustomobject]@{ DisplayName = 'Confidential'; Name = 'Confidential'; Guid = '20000000-0000-0000-0000-000000000000'; ImmutableId = '20000000-0000-0000-0000-000000000000'; Priority = 1 }
            [pscustomobject]@{ DisplayName = 'Highly Confidential'; Name = '30000000-aaaa-0000-0000-000000000000'; Guid = '30000000-0000-0000-0000-000000000000'; ImmutableId = '30000000-0000-0000-0000-000000000000'; Priority = 3 }
            [pscustomobject]@{ DisplayName = 'All Employees'; Name = 'Confidential-AllEmployees'; Guid = '21000000-0000-0000-0000-000000000000'; ImmutableId = '21000000-0000-0000-0000-000000000000'; ParentId = '20000000-0000-0000-0000-000000000000'; Priority = 2 }
            [pscustomobject]@{ DisplayName = 'All Employees'; Name = '31000000-aaaa-0000-0000-000000000000'; Guid = '31000000-0000-0000-0000-000000000000'; ImmutableId = '31000000-0000-0000-0000-000000000000'; ParentId = '30000000-0000-0000-0000-000000000000'; Priority = 4 }
        )
        $script:Policies = @()
    }

    It 'shows labels as display paths and keeps siblings of one name apart' {
        $script:Policies = @(New-Policy @{ Labels = @('Public', 'Confidential-AllEmployees', '31000000-aaaa-0000-0000-000000000000') })
        $Row = (Get-Rows)['Policy']
        $Row.Labels | Should -Be @('Public', 'Confidential / All Employees', 'Highly Confidential / All Employees')
        $Row.LabelCount | Should -Be 3
    }

    It 'keeps a label name it cannot resolve as it was read' {
        $script:Policies = @(New-Policy @{ Labels = @('Public', 'Deleted label') })
        (Get-Rows)['Policy'].Labels | Should -Be @('Public', 'Deleted label')
    }

    It 'describes the scope as <Words>' -ForEach @(
        @{ Fields = @{ ExchangeLocation = @('All') }; Words = 'All users' }
        @{ Fields = @{ ExchangeLocation = @('All'); ExchangeLocationException = @('Break Glass', 'Service Account') }; Words = 'All users except 2' }
        @{ Fields = @{ ExchangeLocation = @('Alex Wilber', 'Megan Bowen'); ModernGroupLocation = @('Finance') }; Words = '3 users and groups' }
        @{ Fields = @{ ModernGroupLocation = @('Finance') }; Words = '1 user or group' }
        @{ Fields = @{}; Words = 'No users or groups' }
    ) {
        $script:Policies = @(New-Policy $Fields)
        (Get-Rows)['Policy'].Scope | Should -Be $Words
    }

    It 'puts each known setting under its plain field and label values as display paths' {
        $script:Policies = @(New-Policy @{ Settings = @(
                    '[mandatory, true]'
                    '[DisableMandatoryInOutlook, True]'
                    '[requiredowngradejustification, false]'
                    '[defaultlabelid, 21000000-0000-0000-0000-000000000000]'
                    '[outlookdefaultlabel, None]'
                    '[teamworkdefaultlabelid, 10000000-0000-0000-0000-000000000000]'
                    '[attachmentaction, Automatic]'
                ) })
        $Row = (Get-Rows)['Policy']
        $Row.UsersMustLabelDocumentsAndEmails | Should -BeOfType [bool]
        $Row.UsersMustLabelDocumentsAndEmails | Should -BeTrue
        $Row.EmailsExemptFromMandatoryLabelling | Should -BeOfType [bool]
        $Row.EmailsExemptFromMandatoryLabelling | Should -BeTrue
        $Row.UsersGiveReasonToRemoveOrLowerLabel | Should -BeOfType [bool]
        $Row.UsersGiveReasonToRemoveOrLowerLabel | Should -BeFalse
        $Row.DefaultLabelForDocuments | Should -Be 'Confidential / All Employees'
        $Row.DefaultLabelForEmails | Should -Be 'None'
        $Row.DefaultLabelForMeetings | Should -Be 'Public'
        $Row.EmailsTakeLabelOfAttachments | Should -Be 'Automatic'
        $Row.UsersMustLabelMeetings | Should -BeNullOrEmpty
        $Row.OtherSettings | Should -BeNullOrEmpty
    }

    It 'keeps unknown keys, and splits a value with commas only at the first one' {
        $script:Policies = @(New-Policy @{ Settings = @('[customurl, https://contoso.com/help?a=1, b=2]', '[siteandgroupmandatory, true]') })
        $Row = (Get-Rows)['Policy']
        $Row.OtherSettings | Should -Be @('customurl: https://contoso.com/help?a=1, b=2', 'siteandgroupmandatory: true')
    }

    It 'reads settings given as Key and Value objects' {
        $script:Policies = @(New-Policy @{ Settings = @([pscustomobject]@{ Key = 'mandatory'; Value = 'True' }) })
        (Get-Rows)['Policy'].UsersMustLabelDocumentsAndEmails | Should -BeTrue
    }

    It 'shows the sync status <DistributionSyncStatus> as <Words>, whatever DistributionStatus reads' -ForEach @(
        @{ DistributionSyncStatus = 'Unknown'; Mode = 'Enforce'; Words = 'Distribution not started yet' }
        @{ DistributionSyncStatus = 'Pending'; Mode = 'Enforce'; Words = 'Being distributed to users (can take up to 24 hours)' }
        @{ DistributionSyncStatus = 'Success'; Mode = 'Enforce'; Words = 'Distributed' }
        @{ DistributionSyncStatus = 'Error'; Mode = 'Enforce'; Words = 'Distribution failed' }
        @{ DistributionSyncStatus = 'Pending'; Mode = 'PendingDeletion'; Words = 'Being deleted' }
        @{ DistributionSyncStatus = 'SomethingNew'; Mode = 'Enforce'; Words = 'SomethingNew' }
    ) {
        $script:Policies = @(New-Policy @{ DistributionSyncStatus = $DistributionSyncStatus; DistributionStatus = 'Pending'; Mode = $Mode })
        $Row = (Get-Rows)['Policy']
        $Row.Status | Should -Be $Words
        $Row.DistributionSyncStatus | Should -Be $DistributionSyncStatus
    }

    It 'resolves labels, status, settings and scope from the saved Purview reads' {
        $script:Labels = $script:Fixture.Labels
        $script:Policies = $script:Fixture.Policies
        $Rows = Get-Rows
        $Rows['Global sensitivity label policy'].Labels | Should -Be @(
            'Personal', 'Public', 'General', 'General / Anyone (unrestricted)', 'General / All Employees (unrestricted)',
            'Confidential', 'Confidential / Anyone (unrestricted)', 'Confidential / All Employees', 'Confidential / Trusted People',
            'Highly Confidential', 'Highly Confidential / All Employees', 'Highly Confidential / Specified People')
        $Rows['Global sensitivity label policy'].DefaultLabelForDocuments | Should -Be 'General / All Employees (unrestricted)'
        $Rows['Confidential-Finance Policy'].Labels | Should -Be @('Confidential - Finance')
        $Rows['Highly Confidential Policy'].Labels | Should -Be @('Project - Falcon')
        $Rows['CIPPLp Probe'].Labels | Should -Be @('CIPPLp B', 'CIPPLp Group', 'CIPPLp Group / CIPPLp Child')
        $Rows['CIPPLp Probe'].DefaultLabelForDocuments | Should -Be 'CIPPLp B'
        foreach ($Name in 'Global sensitivity label policy', 'Confidential-Finance Policy', 'Highly Confidential Policy') {
            $Rows[$Name].Status | Should -Be 'Distributed'
        }
        $Rows['CIPPLp Probe'].Status | Should -Be 'Being distributed to users (can take up to 24 hours)'
        $Rows['CIPPLp Probe'].Scope | Should -Be '1 user or group'
        $Rows['CIPPLp Probe'].ExchangeLocation | Should -Be @('Demo User')
    }

    It 'lists the same labels in the same order whichever order Microsoft returns labels and policy entries' {
        $script:Labels = $script:Fixture.Labels
        $script:Policies = $script:Fixture.Policies
        $Before = Get-Rows
        $ReversedLabels = @($script:Fixture.Labels)
        [array]::Reverse($ReversedLabels)
        $script:Labels = $ReversedLabels
        $script:Policies = foreach ($Policy in $script:Fixture.Policies) {
            $Copy = $Policy.PSObject.Copy()
            $Reversed = @($Policy.Labels)
            [array]::Reverse($Reversed)
            $Copy.Labels = $Reversed
            $Copy
        }
        $After = Get-Rows
        foreach ($Name in $Before.Keys) {
            $After[$Name].Labels | Should -Be $Before[$Name].Labels
        }
    }

    It 'orders labels that share a priority by their display path' {
        $Tied = @(
            [pscustomobject]@{ DisplayName = 'Zeta'; Name = 'Zeta'; Guid = '50000000-0000-0000-0000-000000000000'; Priority = 7 }
            [pscustomobject]@{ DisplayName = 'Alpha'; Name = 'Alpha'; Guid = '60000000-0000-0000-0000-000000000000'; Priority = 7 }
        )
        $script:Policies = @(New-Policy @{ Labels = @('Zeta', 'Alpha') })
        $script:Labels = $Tied
        (Get-Rows)['Policy'].Labels | Should -Be @('Alpha', 'Zeta')
        $script:Labels = @($Tied[1], $Tied[0])
        (Get-Rows)['Policy'].Labels | Should -Be @('Alpha', 'Zeta')
    }

    It 'answers 200 with no rows when the tenant has no policies' {
        $script:Policies = $null
        $null = Get-Rows
        $script:Response.StatusCode | Should -Be 200
        @($script:Response.Body).Count | Should -Be 0
    }

    It 'answers 500 when <FailCmdlet> fails (<ReadMode>)' -ForEach @(
        @{ FailCmdlet = 'Get-Label'; ReadMode = 'Throw' }
        @{ FailCmdlet = 'Get-Label'; ReadMode = 'WriteError' }
        @{ FailCmdlet = 'Get-LabelPolicy'; ReadMode = 'Throw' }
        @{ FailCmdlet = 'Get-LabelPolicy'; ReadMode = 'WriteError' }
    ) {
        $script:Policies = @(New-Policy @{})
        $script:FailCmdlet = $FailCmdlet
        $script:ReadMode = $ReadMode
        $null = Get-Rows
        $script:Response.StatusCode | Should -Be 500
    }
}
