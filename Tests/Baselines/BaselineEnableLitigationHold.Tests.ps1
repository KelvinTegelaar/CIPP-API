BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineEnableLitigationHoldState.ps1')

    $script:Mailboxes = @(
        [PSCustomObject]@{ UPN = 'none@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $false; LitigationHoldDuration = 'Unlimited' }
        [PSCustomObject]@{ UPN = 'short@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $true; LitigationHoldDuration = '30.00:00:00' }
        [PSCustomObject]@{ UPN = 'equal@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $true; LitigationHoldDuration = '3650.00:00:00' }
        [PSCustomObject]@{ UPN = 'long@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $true; LitigationHoldDuration = '7300.00:00:00' }
        [PSCustomObject]@{ UPN = 'forever@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $true; LitigationHoldDuration = 'Unlimited' }
        [PSCustomObject]@{ UPN = 'unknown-status@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $null; LitigationHoldDuration = '7300.00:00:00' }
        [PSCustomObject]@{ UPN = 'unknown-duration@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $true; LitigationHoldDuration = $null }
        [PSCustomObject]@{ UPN = 'garbled-duration@contoso.com'; LicensedForLitigationHold = $true; LitigationHoldEnabled = $true; LitigationHoldDuration = 'soon' }
        [PSCustomObject]@{ UPN = 'unlicensed@contoso.com'; LicensedForLitigationHold = $false; LitigationHoldEnabled = $true; LitigationHoldDuration = '30.00:00:00' }
    )
    function Invoke-Hook {
        param($Days)
        (Get-CIPPBaselineEnableLitigationHoldState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ days = $Days } }) -TenantFilter 'contoso.onmicrosoft.com').Current.offenders
    }
}

Describe 'Get-CIPPBaselineEnableLitigationHoldState' {
    BeforeEach {
        Mock New-CIPPDbRequest { $script:Mailboxes }
    }

    It 'keeps the previous hold-only verdict when no days are set' {
        @(Invoke-Hook '') | Should -Be @('none@contoso.com', 'unknown-status@contoso.com')
    }

    It 'flags a hold shorter than the set days and never a longer one' {
        @(Invoke-Hook '3650') | Should -Contain 'short@contoso.com'
        @(Invoke-Hook '3650') | Should -Not -Contain 'long@contoso.com'
    }

    It 'flags every limited hold when the days are Unlimited' {
        @(Invoke-Hook 'Unlimited') | Should -Be @('equal@contoso.com', 'garbled-duration@contoso.com', 'long@contoso.com', 'none@contoso.com', 'short@contoso.com', 'unknown-duration@contoso.com', 'unknown-status@contoso.com')
    }

    It 'flags a mailbox whose hold status or duration cannot be read when days are set' {
        @(Invoke-Hook '3650') | Should -Be @('garbled-duration@contoso.com', 'none@contoso.com', 'short@contoso.com', 'unknown-duration@contoso.com', 'unknown-status@contoso.com')
    }
}

Describe 'EnableLitigationHold remediation' {
    BeforeAll {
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
        function Get-CippException { param($Exception) }
        function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
        function Get-CIPPTenantCapabilities { param($TenantFilter) }
        function Get-CIPPBaselineDefinition { param($Name) }
        function Wait-CIPPBaselineCacheReady { param($TenantFilter, $Definition, $RunId) $false }
        function Set-CIPPDBCacheMailboxes { param($TenantFilter, $Types) }
        function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $Select) }
        function New-ExoBulkRequest { param($tenantid, $cmdletArray, $useSystemMailbox, $Select, [int]$MaxConcurrency = 1, [switch]$Compliance) }

        $Public = Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public'
        . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
        . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')
        . (Join-Path $Public 'Helpers/Get-CIPPBaselineCommand.ps1')
        . (Join-Path $Public 'Helpers/Expand-CIPPBaselineToken.ps1')
        . (Join-Path $Public 'Helpers/Invoke-CIPPBaselineStandard.ps1')
        . (Join-Path $Public 'Executors/Invoke-CIPPBaselineExoBulkSweep.ps1')

        $script:Definition = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/Exchange Standards/EnableLitigationHold.json') -Raw | ConvertFrom-Json
        function Invoke-Run {
            param($Days, $Cached, $Mode = 'run')
            $script:CachedRows = @(foreach ($Row in $Cached) { [PSCustomObject]@{ UPN = $Row[0]; LicensedForLitigationHold = $true; LitigationHoldEnabled = $Row[1]; LitigationHoldDuration = $Row[2] } })
            $script:Writes = [System.Collections.Generic.List[object]]::new()
            Invoke-CIPPBaselineStandard -Mode $Mode -Item @{
                TenantFilter = 'contoso.onmicrosoft.com'; Standard = 'EnableLitigationHold'; BaseName = 'EnableLitigationHold'
                Variables = [PSCustomObject]@{ days = $Days }; Tiers = @(); AlertEnabled = $false; RemediateEnabled = $true
            }
        }
    }

    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Get-CIPPAzDataTableEntity { @() }
        Mock Set-CIPPBaselineResult { }
        Mock Add-CIPPBaselineHistoryEvent { }
        Mock Send-CIPPBaselineAlert { }
        Mock Write-LogMessage { }
        Mock Set-CIPPDBCacheMailboxes { }
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ EXCHANGE_S_ENTERPRISE = $true } }
        Mock New-CIPPDbRequest { $script:CachedRows }
        Mock New-ExoRequest { }
        Mock New-ExoBulkRequest {
            foreach ($Command in $cmdletArray) {
                $script:Writes.Add($Command.CmdletInput.Parameters)
                [PSCustomObject]@{ Success = $true; OperationGuid = $Command.OperationGuid }
            }
        }
    }

    It 'writes the days set to a cached 30-day hold, from the cache alone' {
        $Result = Invoke-Run -Days '3650' -Cached @(@('short@contoso.com', $true, '30.00:00:00'), @('long@contoso.com', $true, '7300.00:00:00'))
        $script:Writes.Count | Should -Be 1
        $script:Writes[0].Identity | Should -Be 'short@contoso.com'
        $script:Writes[0].LitigationHoldEnabled | Should -BeTrue
        $script:Writes[0].LitigationHoldDuration | Should -Be '3650'
        $Result.Outcome | Should -Be 'Remediated'
        Should -Invoke New-ExoRequest -Times 0 -Exactly
        Should -Invoke Set-CIPPDBCacheMailboxes -Times 1 -Exactly -ParameterFilter { $Types -eq 'None' }
    }

    It 'writes Unlimited to a limited hold when the days are Unlimited' {
        $null = Invoke-Run -Days 'Unlimited' -Cached @(@('limited@contoso.com', $true, '7300.00:00:00'), @('forever@contoso.com', $true, 'Unlimited'))
        @($script:Writes.Identity) | Should -Be @('limited@contoso.com')
        $script:Writes[0].LitigationHoldDuration | Should -Be 'Unlimited'
    }

    It 'with no days set writes what dev writes, only to a mailbox with no hold' {
        $null = Invoke-Run -Days '' -Cached @(@('off@contoso.com', $false, 'Unlimited'), @('short@contoso.com', $true, '30.00:00:00'))
        $script:Writes.Count | Should -Be 1
        ($script:Writes[0].Keys | Sort-Object) -join ',' | Should -Be 'Identity,LitigationHoldEnabled'
        $script:Writes[0].Identity | Should -Be 'off@contoso.com'
    }

    It 'reads no live Exchange or Graph state in the prepare hook' {
        Get-Content (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineEnableLitigationHoldState.ps1') -Raw |
            Should -Not -Match 'New-(Exo|Graph)\w*Request'
        $script:Definition.remediate.executor | Should -Be 'ExoBulkSweep'
    }
}
