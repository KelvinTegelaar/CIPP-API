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
    function Set-CIPPBaselineResult { param($Result, $Prior, $RunId, $Detail) }
    function Send-CIPPBaselineAlert { param($Result) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }
    function Get-CIPPBaselineDefinition { param($Name) }
    function Set-CIPPDBCacheExoRemoteDomain { param($TenantFilter) }
    function Invoke-CIPPBaselineExoBulkSweep { param($Remediate, $TenantFilter, $Current) }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Get-CIPPBaselineCommand.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Expand-CIPPBaselineToken.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Invoke-CIPPBaselineStandard.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineDisableTNEFState.ps1')

    $script:Definition = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/Exchange Standards/DisableTNEF.json') -Raw | ConvertFrom-Json

    function New-EngineItem {
        param($Variables = [PSCustomObject]@{})
        @{
            TenantFilter = 'contoso.onmicrosoft.com'; Standard = 'DisableTNEF'; BaseName = 'DisableTNEF'
            Variables = $Variables; Tiers = @(); AlertEnabled = $false; RemediateEnabled = $true
        }
    }
    function New-Domain {
        param($Identity, $Tnef)
        [PSCustomObject]@{ Identity = $Identity; DomainName = "$Identity.example"; TNEFEnabled = $Tnef } | ConvertTo-Json | ConvertFrom-Json
    }
}

Describe 'DisableTNEF' {
    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Get-CIPPAzDataTableEntity { @() }
        Mock Set-CIPPBaselineResult { }
        Mock Add-CIPPBaselineHistoryEvent { }
        Mock Send-CIPPBaselineAlert { }
        Mock Write-LogMessage { }
        Mock Invoke-CIPPBaselineExoBulkSweep { }
        Mock Set-CIPPDBCacheExoRemoteDomain { }
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ EXCHANGE_S_ENTERPRISE = $true } }
    }

    It 'flags every remote domain that is not off, including one left on the sender setting' {
        Mock New-CIPPDbRequest { @(New-Domain 'Default' $false; New-Domain 'partner.com' $true; New-Domain 'blank.com' $null) }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem) -Mode 'compare'
        $Result.Compliant | Should -BeFalse
        $Result.CurrentValue.offenders | Should -Be @('blank.com', 'partner.com')
    }

    It 'is compliant when every remote domain is off' {
        Mock New-CIPPDbRequest { @(New-Domain 'Default' $false; New-Domain 'partner.com' $false) }
        (Invoke-CIPPBaselineStandard -Item (New-EngineItem) -Mode 'compare').Compliant | Should -BeTrue
    }

    It 'flags the domains that are off or blank when the baseline turns TNEF on' {
        Mock New-CIPPDbRequest { @(New-Domain 'Default' $false; New-Domain 'partner.com' $true; New-Domain 'blank.com' $null) }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{ tnefEnabled = $true })) -Mode 'compare'
        $Result.CurrentValue.offenders | Should -Be @('blank.com')
        $Result.CurrentValue.TNEFEnabled | Should -BeFalse
    }

    It 'keeps grading the Default domain as TNEFEnabled, so a deviation accepted before the change still holds every write' {
        Mock New-CIPPDbRequest { @(New-Domain 'Default' $true; New-Domain 'partner.com' $true) }
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ RowKey = 'DisableTNEF'; StandardName = 'DisableTNEF'; Status = 'Accepted'; LastRun = 1; AcceptedPaths = '{"TNEFEnabled":{"verdict":"accept"}}' } }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem) -Mode 'run'
        $Result.CurrentValue.offenders | Should -Be @('partner.com')
        $Result.Remediated | Should -Not -BeTrue
        Should -Invoke Invoke-CIPPBaselineExoBulkSweep -Times 0 -Exactly
    }

    It 'returns No Data, not compliant, on an empty cache' {
        Mock New-CIPPDbRequest { @() }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem) -Mode 'compare'
        $Result.Compliant | Should -BeFalse
        $Result.Outcome | Should -Not -Be 'Drift'
    }

    It 'sweeps only the domains that differ, Default included, with a real boolean' {
        Mock New-CIPPDbRequest { @(New-Domain 'Default' $null; New-Domain 'ok.com' $false; New-Domain 'partner.com' $true) }
        $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem) -Mode 'run'
        $Result.Remediated | Should -BeTrue
        Should -Invoke Invoke-CIPPBaselineExoBulkSweep -Times 1 -Exactly -ParameterFilter {
            $Write = $Remediate.writes[0]
            @($Current.targets).id -join ',' -eq 'Default,partner.com' -and
            $Write.cmdlet -eq 'Set-RemoteDomain' -and
            $Write.params.Identity -eq '%id%' -and
            $Write.params.TNEFEnabled -is [bool] -and $Write.params.TNEFEnabled -eq $false
        }
    }

    It 'does not write when every remote domain already complies' {
        Mock New-CIPPDbRequest { @(New-Domain 'Default' $false) }
        $null = Invoke-CIPPBaselineStandard -Item (New-EngineItem) -Mode 'run'
        Should -Invoke Invoke-CIPPBaselineExoBulkSweep -Times 0 -Exactly
    }
}
