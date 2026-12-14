BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox) }
    function Get-NormalizedError { param($Message) "$Message" }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-Retention/Invoke-ListRetentionCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-List {
        Invoke-ListRetentionCompliancePolicy -Request ([pscustomobject]@{ Query = [pscustomobject]@{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
    }

    $script:ClassicPolicy = [pscustomobject]@{ Name = 'Mail 7 years'; Guid = '11111111-1111-1111-1111-111111111111'; Type = 'Hold'; ExchangeLocation = @('All'); Applications = @() }
    $script:AppPolicy = [pscustomobject]@{ Name = 'Teams chats 7 years'; Guid = '22222222-2222-2222-2222-222222222222'; Type = 'AppRetention'; HasRules = $false; ExchangeLocation = @('Retention Target'); Applications = @('User:TeamsChatUserInteractions') }
    $script:ClassicRule = [pscustomobject]@{ Name = 'Mail 7 years rule'; Guid = 'aaaaaaaa-0000-0000-0000-000000000001'; Policy = '11111111-1111-1111-1111-111111111111'; RetentionDuration = '2555'; RetentionComplianceAction = 'Keep' }
    $script:AppRule = [pscustomobject]@{ Name = 'Teams chats 7 years rule'; Guid = 'aaaaaaaa-0000-0000-0000-000000000002'; Policy = '22222222-2222-2222-2222-222222222222'; RetentionDuration = '1'; RetentionComplianceAction = 'KeepAndDelete' }
}

Describe 'Invoke-ListRetentionCompliancePolicy' {
    BeforeEach {
        $script:Reads = @{
            Classic  = @($script:ClassicPolicy)
            Teams    = @()
            App      = @($script:AppPolicy)
            Rules    = @($script:ClassicRule)
            AppRules = @($script:AppRule)
        }
        Mock New-ExoRequest {
            switch ($cmdlet) {
                'Get-RetentionCompliancePolicy' { if ($cmdParams.TeamsPolicyOnly) { $script:Reads.Teams } else { $script:Reads.Classic } }
                'Get-AppRetentionCompliancePolicy' { $script:Reads.App }
                'Get-RetentionComplianceRule' { $script:Reads.Rules }
                'Get-AppRetentionComplianceRule' { $script:Reads.AppRules }
            }
        }
    }

    It 'lists an app retention policy beside the classic ones, scoped by its applications' {
        $Response = Invoke-List

        $Response.StatusCode | Should -Be 200
        $Rows = @($Response.Body)
        $Rows.Name | Should -Be @('Mail 7 years', 'Teams chats 7 years')
        $App = $Rows.Where({ $_.Name -eq 'Teams chats 7 years' })[0]
        $App.Type | Should -Be 'AppRetention'
        $App.ScopedLocations | Should -Be 'Teams Chats'
        $App.RuleCount | Should -Be 1
        $App.RetentionAction | Should -Be 'KeepAndDelete'
        $App.RetentionDuration | Should -Be '1'
        $Rows.Where({ $_.Name -eq 'Mail 7 years' })[0].ScopedLocations | Should -Be 'Exchange'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-AppRetentionCompliancePolicy' -and $cmdParams.DistributionDetail -and $AsApp }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-AppRetentionComplianceRule' -and $AsApp }
    }

    It 'joins each rule to its own family when the classic rule read <Shape>' -ForEach @(
        @{ Shape = 'returns only classic rules'; Rules = 'Classic' }
        @{ Shape = 'also returns app rules'; Rules = 'Both' }
    ) {
        if ($Rules -eq 'Both') { $script:Reads.Rules = @($script:ClassicRule, $script:AppRule) }

        $Rows = @((Invoke-List).Body)

        foreach ($Row in $Rows) { $Row.RuleCount | Should -Be 1 -Because $Row.Name }
        $Rows.Where({ $_.Name -eq 'Teams chats 7 years' })[0].AssociatedRules.Name | Should -Be 'Teams chats 7 years rule'
        $Rows.Where({ $_.Name -eq 'Mail 7 years' })[0].AssociatedRules.Name | Should -Be 'Mail 7 years rule'
    }

    It 'lists a policy once when more than one read returns it' {
        $script:Reads.Classic = @($script:ClassicPolicy, $script:AppPolicy)
        $script:Reads.Teams = @($script:ClassicPolicy)

        @((Invoke-List).Body).Name | Should -Be @('Mail 7 years', 'Teams chats 7 years')
    }

    It 'shows <Applications> as <Expected>' -ForEach @(
        @{ Applications = @('Group:MicrosoftTeams'); Expected = 'Teams Channel Messages' }
        @{ Applications = @('User:MicrosoftTeamsChannelMessages'); Expected = 'Teams Private Channel Messages' }
        @{ Applications = @('User:MicrosoftTeamsCallLog'); Expected = 'Teams Call Logs and Call Data Records' }
        @{ Applications = @('User:M365Copilot,CopilotStudio,SQLCopilot'); Expected = 'Microsoft Copilot Experiences' }
        @{ Applications = @('User:MicrosoftCopilotMemory'); Expected = 'Microsoft Copilot Memory' }
        @{ Applications = @('User:Yammer', 'Group:Yammer'); Expected = 'Viva Engage' }
        @{ Applications = @('User:MicrosoftTeams'); Expected = 'User:MicrosoftTeams' }
    ) {
        $script:Reads.App = @([pscustomobject]@{ Name = 'Scoped'; Guid = '33333333-3333-3333-3333-333333333333'; Type = 'AppRetention'; HasRules = $false; Applications = $Applications })

        $Row = @((Invoke-List).Body).Where({ $_.Name -eq 'Scoped' })[0]

        $Row.ScopedLocations | Should -Be $Expected
        $Row.RuleCount | Should -Be 0
    }

    It 'lists a policy the portal made for Teams chats and channel messages together, with its one rule' {
        $script:Reads.App = @([pscustomobject]@{
                Name = 'Teams 7 years'; Guid = '697e8af2-c2db-4a47-89d7-2873a148da5f'; Type = 'AppRetention'; HasRules = $false
                Applications = @('Group:MicrosoftTeams', 'User:TeamsChatUserInteractions')
                ExchangeLocation = @('Adele Vance'); ModernGroupLocation = @('Mark8ProjectTeam')
            })
        $script:Reads.AppRules = @([pscustomobject]@{
                Name = 'Teams 7 years'; Guid = '4bd2a6e7-0000-0000-0000-000000000001'; Policy = '697e8af2-c2db-4a47-89d7-2873a148da5f'
                RetentionDuration = '2555'; ExpirationDateOption = 'CreationAgeInDays'; RetentionComplianceAction = 'Keep'
            })

        $Row = @((Invoke-List).Body).Where({ $_.Name -eq 'Teams 7 years' })[0]

        $Row.ScopedLocations | Should -Be 'Teams Channel Messages, Teams Chats'
        $Row.RuleCount | Should -Be 1
        $Row.AssociatedRules.Name | Should -Be 'Teams 7 years'
        $Row.RetentionAction | Should -Be 'Keep'
        $Row.RetentionDuration | Should -Be '2555'
    }

    It 'lists an app policy that has no rule without a rule, action or duration' {
        $script:Reads.AppRules = $null

        $Response = Invoke-List

        $Response.StatusCode | Should -Be 200
        $Row = @($Response.Body).Where({ $_.Name -eq 'Teams chats 7 years' })[0]
        $Row.ScopedLocations | Should -Be 'Teams Chats'
        $Row.RuleCount | Should -Be 0
        @($Row.AssociatedRules).Count | Should -Be 0
        $Row.RetentionAction | Should -BeNullOrEmpty
        $Row.RetentionDuration | Should -BeNullOrEmpty
    }

    It 'answers 500 with no rows when the <Label> read fails' -ForEach @(
        @{ Label = 'retention policies'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and -not $cmdParams.TeamsPolicyOnly } }
        @{ Label = 'Teams-only retention policies'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly } }
        @{ Label = 'Teams, Viva Engage and Copilot retention policies'; Filter = { $cmdlet -eq 'Get-AppRetentionCompliancePolicy' } }
        @{ Label = 'retention rules'; Filter = { $cmdlet -eq 'Get-RetentionComplianceRule' } }
        @{ Label = 'Teams, Viva Engage and Copilot retention rules'; Filter = { $cmdlet -eq 'Get-AppRetentionComplianceRule' } }
    ) {
        Mock New-ExoRequest { throw 'Access denied' } -ParameterFilter $Filter

        $Response = Invoke-List

        $Response.StatusCode | Should -Be 500
        @($Response.Body).Count | Should -Be 1
        @($Response.Body)[0] | Should -Be "Could not read the $($Label): Access denied"
    }
}

Describe 'Invoke-ListRetentionCompliancePolicy when a read writes a non-terminating error' {
    BeforeAll {
        function New-ExoRequest {
            [CmdletBinding()]
            param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox)
            if (& $script:FailWhen) { Write-Error 'Access denied'; return }
            switch ($cmdlet) {
                'Get-RetentionCompliancePolicy' { if (-not $cmdParams.TeamsPolicyOnly) { $script:ClassicPolicy } }
                'Get-AppRetentionCompliancePolicy' { $script:AppPolicy }
                'Get-RetentionComplianceRule' { $script:ClassicRule }
                'Get-AppRetentionComplianceRule' { $script:AppRule }
            }
        }
    }

    It 'answers 500 with no rows when the <Label> read fails' -ForEach @(
        @{ Label = 'retention policies'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and -not $cmdParams.TeamsPolicyOnly } }
        @{ Label = 'Teams-only retention policies'; Filter = { $cmdlet -eq 'Get-RetentionCompliancePolicy' -and $cmdParams.TeamsPolicyOnly } }
        @{ Label = 'Teams, Viva Engage and Copilot retention policies'; Filter = { $cmdlet -eq 'Get-AppRetentionCompliancePolicy' } }
        @{ Label = 'retention rules'; Filter = { $cmdlet -eq 'Get-RetentionComplianceRule' } }
        @{ Label = 'Teams, Viva Engage and Copilot retention rules'; Filter = { $cmdlet -eq 'Get-AppRetentionComplianceRule' } }
    ) {
        $ErrorActionPreference = 'Continue'
        $script:FailWhen = $Filter

        $Response = Invoke-List 2>$null

        $Response.StatusCode | Should -Be 500
        @($Response.Body).Count | Should -Be 1
        @($Response.Body)[0] | Should -Be "Could not read the $($Label): Access denied"
    }
}
