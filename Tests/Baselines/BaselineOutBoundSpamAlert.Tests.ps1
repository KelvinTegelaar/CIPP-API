# OutBoundSpamAlert: the ExoHostedOutboundSpamFilterPolicy cache, a prepare hook and one
# Set-HostedOutboundSpamFilterPolicy. These tests run the REAL definition and hook through the REAL engine against a mocked cache row.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Write-LogMessage { param($API, $tenant, $message, $Sev, $LogData) }
    function Set-CippBaselineRunContext { param($RunId) }
    function Update-CippQueueEntry { param($RowKey, $Status, $Name) }
    function Get-CippTable { param($tablename) @{} }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value" }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Remove-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Add-CIPPBaselineHistoryEvent { param($TenantFilter, $Standard, $Mode, $TriggeredBy, $Outcome, $Detail, $RunId, $Remediated) }
    function Set-CIPPBaselineResult { param($Result, $Prior, $RunId) }
    function Send-CIPPBaselineAlert { param($Result) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }
    function Get-CIPPBaselineDefinition { param($Name) }
    function Wait-CIPPBaselineCacheReady { param($TenantFilter, $Definition, $RunId) $false }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $useSystemMailbox, [switch]$Compliance) }
    function Get-CippException { param($Exception) }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Get-CIPPBaselineCommand.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Expand-CIPPBaselineToken.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Invoke-CIPPBaselineStandard.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineOutBoundSpamAlertState.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineExoRequest.ps1')

    $script:Definition = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/Exchange Standards/OutBoundSpamAlert.json') -Raw | ConvertFrom-Json

    function New-EngineItem {
        param($BccContact, $BccMail = $true)
        @{
            TenantFilter = 'contoso.onmicrosoft.com'; Standard = 'OutBoundSpamAlert'; BaseName = 'OutBoundSpamAlert'; Tiers = @(); AlertEnabled = $false; RemediateEnabled = $true
            Variables = [PSCustomObject]@{ NotifyOutboundSpam = $true; OutboundSpamContact = 'alerts@contoso.com'; BccSuspiciousOutboundMail = $BccMail; BccSuspiciousOutboundContact = $BccContact }
        }
    }
    function New-CachedPolicy {
        param([string[]]$Bcc, $Notify = 'alerts@contoso.com')
        [PSCustomObject]@{
            Name = 'Default'; NotifyOutboundSpam = $true; NotifyOutboundSpamRecipients = @($Notify)
            BccSuspiciousOutboundMail = $true; BccSuspiciousOutboundAdditionalRecipients = $Bcc
        } | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    }
}

Describe 'OutBoundSpamAlert BCC recipient' {
    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Get-CIPPAzDataTableEntity { @() }
        Mock Set-CIPPBaselineResult {}
        Mock Add-CIPPBaselineHistoryEvent {}
        Mock Send-CIPPBaselineAlert {}
        Mock Write-LogMessage {}
        Mock New-ExoRequest {}
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ EXCHANGE_S_ENTERPRISE = $true } }
    }

    It 'grades the same recipient as compliant whatever its case' {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc 'SecOps@Contoso.com' }
        (Invoke-CIPPBaselineStandard -Item (New-EngineItem 'secops@contoso.com') -Mode 'compare').Compliant | Should -BeTrue
    }

    It 'is compliant and writes nothing when the recipient is among the tenant recipients' {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc @('other@contoso.com', 'SecOps@Contoso.com') }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem 'secops@contoso.com') -Mode 'run'
        $Result.Compliant | Should -BeTrue
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'drifts and adds only the recipient when the cache says the tenant BCCs <Shape>' -ForEach @(
        @{ Shape = 'a different recipient'; Bcc = @('other@contoso.com') }
        @{ Shape = 'two other recipients'; Bcc = @('a@contoso.com', 'b@contoso.com') }
    ) {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc $Bcc }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem 'secops@contoso.com') -Mode 'run'
        $Result.Outcome | Should -Be 'Remediated'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $Edit = $cmdParams.BccSuspiciousOutboundAdditionalRecipients
            $Edit.'@odata.type' -eq '#Exchange.GenericHashTable' -and @($Edit.Add) -join '|' -ceq 'secops@contoso.com' -and
            @($Edit.PSObject.Properties).Count -eq 2
        }
    }

    It 'leaves the recipient out of a write another setting needs when the tenant already has it' {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc @('other@contoso.com', 'SecOps@Contoso.com') -Notify 'someone@contoso.com' }
        $null = Invoke-CIPPBaselineStandard -Item (New-EngineItem 'secops@contoso.com') -Mode 'run'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { -not $cmdParams.ContainsKey('BccSuspiciousOutboundAdditionalRecipients') }
    }

    It 'sends an ungraded recipient as the saved text when it is <Shape>' -ForEach @(
        @{ Shape = 'only spaces'; Contact = '   '; BccMail = $true }
        @{ Shape = 'several addresses'; Contact = 'a@contoso.com, b@contoso.com'; BccMail = $true }
        @{ Shape = 'saved with the copies switched off'; Contact = 'secops@contoso.com'; BccMail = $false }
        @{ Shape = 'saved with the copies switch left unset'; Contact = 'secops@contoso.com'; BccMail = '' }
    ) {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc @('a@contoso.com') -Notify 'someone@contoso.com' }
        $null = Invoke-CIPPBaselineStandard -Item (New-EngineItem $Contact $BccMail) -Mode 'run'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdParams.BccSuspiciousOutboundAdditionalRecipients -ceq $Contact }
    }

    It 'preserves an override with several recipients saved as an array' {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc @('a@contoso.com') -Notify 'someone@contoso.com' }
        $Contacts = @('a@contoso.com', 'b@contoso.com')
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem $Contacts) -Mode 'run'
        $Result.ExpectedValue.PSObject.Properties.Name | Should -Not -Contain 'BccSuspiciousOutboundAdditionalRecipients'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $Recipients = $cmdParams.BccSuspiciousOutboundAdditionalRecipients
            $Recipients -is [array] -and ($Recipients -join '|') -ceq 'a@contoso.com|b@contoso.com'
        }
    }

    It 'sends no recipient when it is left blank' {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc @('a@contoso.com') -Notify 'someone@contoso.com' }
        $null = Invoke-CIPPBaselineStandard -Item (New-EngineItem '') -Mode 'run'
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { -not $cmdParams.ContainsKey('BccSuspiciousOutboundAdditionalRecipients') }
    }

    It 'writes nothing and reports an error when the policy cannot be read' {
        Mock New-CIPPDbRequest { }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem 'secops@contoso.com') -Mode 'run'
        $Result.Outcome | Should -Be 'Error'
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'grades no recipient when it is <Shape>' -ForEach @(
        @{ Shape = 'left blank'; Contact = ''; BccMail = $true }
        @{ Shape = 'only spaces'; Contact = '   '; BccMail = $true }
        @{ Shape = 'several addresses'; Contact = 'a@contoso.com, b@contoso.com'; BccMail = $true }
        @{ Shape = 'saved with the copies switched off'; Contact = 'secops@contoso.com'; BccMail = $false }
        @{ Shape = 'saved with the copies switch left unset'; Contact = 'secops@contoso.com'; BccMail = '' }
    ) {
        Mock New-CIPPDbRequest {
            $Policy = New-CachedPolicy -Bcc @('a@contoso.com', 'b@contoso.com')
            $Policy.BccSuspiciousOutboundMail = $BccMail -ne $false
            $Policy
        }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem $Contact $BccMail) -Mode 'compare'
        $Result.Compliant | Should -BeTrue
        $Result.ExpectedValue.PSObject.Properties.Name | Should -Not -Contain 'BccSuspiciousOutboundAdditionalRecipients'
    }

    It 'still grades the alert recipient' {
        Mock New-CIPPDbRequest { New-CachedPolicy -Bcc 'secops@contoso.com' -Notify 'someone@contoso.com' }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem 'secops@contoso.com') -Mode 'compare'
        @($Result.Diff).Property | Should -Be @('NotifyOutboundSpamRecipients.0')
    }
}
