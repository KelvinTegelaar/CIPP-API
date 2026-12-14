# Exchange refuses Set-HostedContentFilterRule and Set-AntiPhishRule when the policy parameter names the policy the
# rule is already linked to ("Policy ... already has rule ... associated with it"), so an overwrite restore of an
# existing rule sends the policy link only when the rule has moved to another policy.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function Get-CIPPBackup { param($Type, $Name) }
    function Get-Tenants { param($TenantFilter) }
    function Get-CIPPTenantLookup { @{ 'contoso.onmicrosoft.com' = @{ customerId = 'contoso-id' } } }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdparams, [bool]$UseSystemMailbox) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }

    . (Join-Path $Public 'New-CIPPRestoreTask.ps1')

    function Invoke-RuleRestore {
        param($Task, $LinkProperty, $LiveRules, $State = 'Disabled', $FailCommand)
        $Stored = [pscustomobject]@{
            TenantFilter = 'contoso.onmicrosoft.com'
            $Task = @{
                policies = @(@{ Identity = 'Scoped'; Name = 'Scoped'; AdminDisplayName = 'Original policy' })
                rules    = @(@{ Identity = 'Scoped'; Name = 'Scoped'; $LinkProperty = 'Scoped'; SentTo = @('a@contoso.com'); Priority = 0; State = $State })
            } | ConvertTo-Json -Depth 5
        }
        Mock Get-CIPPBackup { $Stored }
        Mock New-ExoRequest {
            [pscustomobject]@{ Identity = 'Default'; IsDefault = $true }
            [pscustomobject]@{ Identity = 'Scoped'; Name = 'Scoped' }
        } -ParameterFilter { $cmdlet -like 'Get-*Policy' }
        Mock New-ExoRequest { $LiveRules } -ParameterFilter { $cmdlet -like 'Get-*Rule' }
        if ($FailCommand) {
            Mock New-ExoRequest { throw 'Exchange write failed' } -ParameterFilter { $cmdlet -eq $FailCommand }
        }
        Mock New-ExoRequest { }
        Mock Write-LogMessage { }
        New-CIPPRestoreTask -Task $Task -TenantFilter 'contoso.onmicrosoft.com' -backup 'contoso_2026-12-07-2245' -overwrite $true -APINAME 'Restore' -Headers @{}
    }

    function Invoke-RulesRestore {
        param($Task, $LinkProperty, $Rules, $Live, $Final, $FinalRead = 'rules', $Writes)
        $Stored = [pscustomobject]@{
            TenantFilter = 'contoso.onmicrosoft.com'
            $Task = @{
                policies = @()
                rules    = @(foreach ($Rule in $Rules) { @{ Identity = $Rule.Name; Name = $Rule.Name; $LinkProperty = $Rule.Name; Priority = $Rule.Priority; State = 'Enabled' } })
            } | ConvertTo-Json -Depth 5
        }
        $Reads = [System.Collections.Generic.Queue[object]]::new()
        $Reads.Enqueue(@(foreach ($Rule in $Live) { [pscustomobject]@{ Identity = $Rule.Name; $LinkProperty = $Rule.Name; Priority = $Rule.Priority; State = 'Enabled' } }))
        switch ($FinalRead) {
            'rules' { $Reads.Enqueue(@(foreach ($Rule in $Final) { [pscustomobject]@{ Identity = $Rule.Name; $LinkProperty = $Rule.Name; Priority = $Rule.Priority; State = 'Enabled' } })) }
            'returns a warning' { $Reads.Enqueue('Exchange could not load the rules') }
        }
        Mock Get-CIPPBackup { $Stored }
        Mock New-ExoRequest { [pscustomobject]@{ Identity = 'Default'; IsDefault = $true } } -ParameterFilter { $cmdlet -like 'Get-*Policy' }
        Mock New-ExoRequest { if ($Reads.Count) { $Reads.Dequeue() } else { throw 'Exchange read failed' } } -ParameterFilter { $cmdlet -like 'Get-*Rule' }
        Mock New-ExoRequest { if ($null -ne $Writes) { $Writes.Add(@{ Cmdlet = $cmdlet; Params = $cmdparams }) } } -ParameterFilter { $cmdlet -like 'New-*Rule' -or $cmdlet -like 'Set-*Rule' }
        Mock New-ExoRequest { }
        Mock Write-LogMessage { }
        New-CIPPRestoreTask -Task $Task -TenantFilter 'contoso.onmicrosoft.com' -backup 'contoso_2026-12-07-2245' -overwrite $true -APINAME 'Restore' -Headers @{}
    }
}

Describe 'New-CIPPRestoreTask rule restore' {
    It 'makes no <Task> writes when the <Read> read <Outcome>' -TestCases @(
        foreach ($Kind in @(
                @{ Task = 'antispam'; Link = 'HostedContentFilterPolicy'; Rule = 'HostedContentFilterRule'; Default = 'Default' }
                @{ Task = 'antiphishing'; Link = 'AntiPhishPolicy'; Rule = 'AntiPhishRule'; Default = 'Office365 AntiPhish Default' }
            )) {
            @{ Kind = $Kind; Task = $Kind.Task; Read = 'policy'; Outcome = 'throws' }
            @{ Kind = $Kind; Task = $Kind.Task; Read = 'rule'; Outcome = 'throws' }
            @{ Kind = $Kind; Task = $Kind.Task; Read = 'policy'; Outcome = 'returns no policies' }
            @{ Kind = $Kind; Task = $Kind.Task; Read = 'rule'; Outcome = 'returns a warning instead of rules' }
        }
    ) {
        $Stored = [pscustomobject]@{
            TenantFilter = 'contoso.onmicrosoft.com'
            $Task = @{
                policies = @(@{ Identity = 'Scoped'; Name = 'Scoped' })
                rules    = @(@{ Identity = 'Scoped'; Name = 'Scoped'; ($Kind.Link) = 'Scoped'; Priority = 0; State = 'Disabled' })
            } | ConvertTo-Json -Depth 5
        }
        $ReadCommand = if ($Read -eq 'policy') { "Get-$($Kind.Link)" } else { "Get-$($Kind.Rule)" }
        Mock Get-CIPPBackup { $Stored }
        Mock New-ExoRequest { [pscustomobject]@{ Identity = $Kind.Default; IsDefault = $true } } -ParameterFilter { $cmdlet -like 'Get-*Policy' }
        Mock New-ExoRequest { [pscustomobject]@{ Identity = 'Scoped'; State = 'Enabled' } } -ParameterFilter { $cmdlet -like 'Get-*Rule' }
        Mock New-ExoRequest {
            switch ($Outcome) {
                'throws' { throw 'Exchange read failed' }
                'returns a warning instead of rules' { 'Exchange could not load the rules' }
            }
        } -ParameterFilter { $cmdlet -eq $ReadCommand }
        Mock New-ExoRequest { }
        Mock Write-LogMessage { }

        $Results = @(New-CIPPRestoreTask -Task $Task -TenantFilter 'contoso.onmicrosoft.com' -backup 'contoso_2026-12-07-2245' -overwrite $true -APINAME 'Restore' -Headers @{})

        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -notlike 'Get-*' }
        $Results.Count | Should -Be 1
        $Results[0] | Should -Match '^Could not obtain Anti-(Spam|Phishing) Configuration:'
    }

    It 'updates an existing <Task> rule without re-linking it to its own policy' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Cmdlet = 'Set-HostedContentFilterRule' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Cmdlet = 'Set-AntiPhishRule' }
    ) {
        $null = Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -LiveRules @([pscustomobject]@{ Identity = 'Scoped'; $LinkProperty = 'Scoped' })

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq $Cmdlet -and $cmdparams.Identity -eq 'Scoped' -and $cmdparams.SentTo -eq 'a@contoso.com' -and -not $cmdparams.ContainsKey($LinkProperty)
        }
    }

    It 're-links an existing <Task> rule that has moved to another policy' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Cmdlet = 'Set-HostedContentFilterRule' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Cmdlet = 'Set-AntiPhishRule' }
    ) {
        $null = Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -LiveRules @([pscustomobject]@{ Identity = 'Scoped'; $LinkProperty = 'Other' })

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq $Cmdlet -and $cmdparams.$LinkProperty -eq 'Scoped' }
    }

    It 'recreates a deleted <Task> rule linked to its policy' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Cmdlet = 'New-HostedContentFilterRule' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Cmdlet = 'New-AntiPhishRule' }
    ) {
        $null = Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -LiveRules @()

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq $Cmdlet -and $cmdparams.Name -eq 'Scoped' -and $cmdparams.$LinkProperty -eq 'Scoped' }
    }

    It 'sets an existing <Task> rule back to <State> with <StateCmdlet>' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; State = 'Disabled'; Live = 'Enabled'; StateCmdlet = 'Disable-HostedContentFilterRule' }
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; State = 'Enabled'; Live = 'Disabled'; StateCmdlet = 'Enable-HostedContentFilterRule' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; State = 'Disabled'; Live = 'Enabled'; StateCmdlet = 'Disable-AntiPhishRule' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; State = 'Enabled'; Live = 'Disabled'; StateCmdlet = 'Enable-AntiPhishRule' }
    ) {
        $null = Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -State $State -LiveRules @([pscustomobject]@{ Identity = 'Scoped'; $LinkProperty = 'Scoped'; State = $Live })

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq $StateCmdlet -and $cmdparams.Identity -eq 'Scoped' -and $cmdparams.Count -eq 1 }
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -like 'Set-*' -and $cmdparams.ContainsKey('Enabled') }
    }

    It 'leaves the state of an existing <Task> rule alone when it matches the backup' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy' }
    ) {
        $null = Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -LiveRules @([pscustomobject]@{ Identity = 'Scoped'; $LinkProperty = 'Scoped'; State = 'Disabled' })

        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -like 'Enable-*' -or $cmdlet -like 'Disable-*' }
    }

    It 'does not change the scope of an enabled <Task> rule if it cannot disable it' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; StateCmdlet = 'Disable-HostedContentFilterRule'; SetCmdlet = 'Set-HostedContentFilterRule' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; StateCmdlet = 'Disable-AntiPhishRule'; SetCmdlet = 'Set-AntiPhishRule' }
    ) {
        $Results = Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -FailCommand $StateCmdlet -LiveRules @([pscustomobject]@{ Identity = 'Scoped'; $LinkProperty = 'Scoped'; State = 'Enabled'; SentTo = @('b@contoso.com') })

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq $StateCmdlet }
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -eq $SetCmdlet }
        @($Results) -match '^Could not restore Anti-(spam|phishing) rule Scoped' | Should -HaveCount 1
    }

    It 'does not activate an <Task> rule when its policy update fails (existing rule: <Existing>)' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Existing = $true }
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Existing = $false }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Existing = $true }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Existing = $false }
    ) {
        $LiveRules = if ($Existing) { [pscustomobject]@{ Identity = 'Scoped'; $LinkProperty = 'Scoped'; State = 'Disabled' } }
        $Results = @(Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -State 'Enabled' -FailCommand "Set-$LinkProperty" -LiveRules $LiveRules)

        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -like 'Enable-*Rule' -or ($cmdlet -like 'New-*Rule' -and $cmdparams.Enabled) }
        $Results -match '^Could not restore Anti-(spam|phishing) rule Scoped.*linked policy' | Should -HaveCount 1
    }

    It 'restores <Task> rules in their backed-up order and adds nothing to their lines' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Kind = 'anti-spam' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Kind = 'anti-phishing' }
    ) {
        $Writes = [System.Collections.Generic.List[object]]::new()
        $Results = @(Invoke-RulesRestore -Task $Task -LinkProperty $LinkProperty -Writes $Writes `
                -Rules @(@{ Name = 'Third'; Priority = 2 }, @{ Name = 'First'; Priority = 0 }, @{ Name = 'Second'; Priority = 1 }) `
                -Final @(@{ Name = 'First'; Priority = 0 }, @{ Name = 'Second'; Priority = 1 }, @{ Name = 'Third'; Priority = 2 }))

        $Writes.Params.Name -join ',' | Should -Be 'First,Second,Third'
        $Writes.Params.Priority -join ',' | Should -Be '0,1,2'
        $Results | Should -Contain "Restored $Kind rule First from backup."
        $Results | Should -Contain "Restored $Kind rule Third from backup."
        ($Results -like '*priority*').Count | Should -Be 0
    }

    It 'caps an <Task> rule past the end of the list and reports where it ended (existing rule: <Existing>)' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Kind = 'anti-spam'; Existing = $false }
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Kind = 'anti-spam'; Existing = $true }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Kind = 'anti-phishing'; Existing = $false }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Kind = 'anti-phishing'; Existing = $true }
    ) {
        $Writes = [System.Collections.Generic.List[object]]::new()
        $Live = @(@{ Name = 'Other'; Priority = 0 }; if ($Existing) { @{ Name = 'Scoped'; Priority = 1 } })
        $Results = @(Invoke-RulesRestore -Task $Task -LinkProperty $LinkProperty -Writes $Writes -Rules @(@{ Name = 'Scoped'; Priority = 3 }) -Live $Live `
                -Final @(@{ Name = 'Other'; Priority = 0 }, @{ Name = 'Scoped'; Priority = 1 }))

        $Writes.Params.Priority | Should -Be 1
        $Writes.Cmdlet | Should -BeLike $(if ($Existing) { 'Set-*' } else { 'New-*' })
        $Results | Should -Contain "Restored $Kind rule Scoped from backup. It is at priority 1; the backup had priority 3, because other rules were not part of this restore or the tenant has fewer rules now."
    }

    It 'reports the final priority of an <Task> rule that a later write in the same restore moved' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Kind = 'anti-spam' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Kind = 'anti-phishing' }
    ) {
        $Writes = [System.Collections.Generic.List[object]]::new()
        $Results = @(Invoke-RulesRestore -Task $Task -LinkProperty $LinkProperty -Writes $Writes `
                -Rules @(@{ Name = 'Created'; Priority = 2 }, @{ Name = 'Moved'; Priority = 3 }) `
                -Live @(@{ Name = 'Moved'; Priority = 0 }, @{ Name = 'Other1'; Priority = 1 }, @{ Name = 'Other2'; Priority = 2 }) `
                -Final @(@{ Name = 'Other1'; Priority = 0 }, @{ Name = 'Created'; Priority = 1 }, @{ Name = 'Other2'; Priority = 2 }, @{ Name = 'Moved'; Priority = 3 }))

        $Writes.Params.Priority -join ',' | Should -Be '2,3'
        $Results | Should -Contain "Restored $Kind rule Created from backup. It is at priority 1; the backup had priority 2, because other rules were not part of this restore or the tenant has fewer rules now."
        $Results | Should -Contain "Restored $Kind rule Moved from backup."
    }

    It 'reports each <Task> rule at its own final priority when both were past the end' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Kind = 'anti-spam' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Kind = 'anti-phishing' }
    ) {
        $Results = @(Invoke-RulesRestore -Task $Task -LinkProperty $LinkProperty `
                -Rules @(@{ Name = 'A'; Priority = 3 }, @{ Name = 'B'; Priority = 4 }) `
                -Live @(@{ Name = 'Other'; Priority = 0 }, @{ Name = 'A'; Priority = 1 }, @{ Name = 'B'; Priority = 2 }) `
                -Final @(@{ Name = 'Other'; Priority = 0 }, @{ Name = 'A'; Priority = 1 }, @{ Name = 'B'; Priority = 2 }))

        $Results | Should -Contain "Restored $Kind rule A from backup. It is at priority 1; the backup had priority 3, because other rules were not part of this restore or the tenant has fewer rules now."
        $Results | Should -Contain "Restored $Kind rule B from backup. It is at priority 2; the backup had priority 4, because other rules were not part of this restore or the tenant has fewer rules now."
    }

    It 'says an <Task> rule''s final priority could not be confirmed when the read-back <FinalRead>' -TestCases @(
        foreach ($Kind in @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Kind = 'anti-spam' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Kind = 'anti-phishing' }
    )) {
            @{ Task = $Kind.Task; LinkProperty = $Kind.LinkProperty; Kind = $Kind.Kind; FinalRead = 'throws' }
            @{ Task = $Kind.Task; LinkProperty = $Kind.LinkProperty; Kind = $Kind.Kind; FinalRead = 'returns a warning' }
        }
    ) {
        $Results = @(Invoke-RulesRestore -Task $Task -LinkProperty $LinkProperty -Rules @(@{ Name = 'Scoped'; Priority = 0 }) -FinalRead $FinalRead)

        $Results | Should -Contain "Restored $Kind rule Scoped from backup. Its final priority could not be confirmed."
    }

    It 'recreates a deleted <Task> rule as <State>' -TestCases @(
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Cmdlet = 'New-HostedContentFilterRule'; State = 'Disabled' }
        @{ Task = 'antispam'; LinkProperty = 'HostedContentFilterPolicy'; Cmdlet = 'New-HostedContentFilterRule'; State = 'Enabled' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Cmdlet = 'New-AntiPhishRule'; State = 'Disabled' }
        @{ Task = 'antiphishing'; LinkProperty = 'AntiPhishPolicy'; Cmdlet = 'New-AntiPhishRule'; State = 'Enabled' }
    ) {
        $null = Invoke-RuleRestore -Task $Task -LinkProperty $LinkProperty -State $State -LiveRules @()

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq $Cmdlet -and $cmdparams.Enabled -eq ($State -eq 'Enabled') -and $cmdparams.Enabled -is [bool] }
    }
}
