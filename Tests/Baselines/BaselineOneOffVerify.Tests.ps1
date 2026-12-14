# Deferred post-remediation verification. Every mode returns impact records, the run's
# PostExecution refreshes the written caches and then compares again, and a compare that runs
# before that refresh lands leaves the optimistic pending row alone instead of re-detecting the
# fixed drift from the pre-write cache.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Write-LogMessage { param($API, $tenant, $message, $Sev, $LogData) }
    function Set-CippBaselineRunContext { param($RunId) }
    function Set-CippUserAgentContext { param($Headers, $Source, $TaskId, $TemplateId) }
    function Update-CippQueueEntry { param($RowKey, $Status, $Name) }
    function Get-CIPPBaselineDefinition { param($Name) }
    function Get-CippTable { param($tablename) @{} }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value" -replace "'", "''" }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Remove-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Add-CIPPBaselineHistoryEvent { param($TenantFilter, $Standard, $Mode, $TriggeredBy, $Outcome, $Detail, $Diff, $RunId, $Remediated) }
    function Set-CIPPBaselineResult { param($Result, $Prior, $RunId) }
    function Send-CIPPBaselineAlert { param($Result) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }
    function Wait-CIPPBaselineCacheReady { param($TenantFilter, $Definition, $RunId) $false }
    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
    function Set-CIPPDBCacheTestCache { param($TenantFilter) }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Get-CIPPBaselineCommand.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Expand-CIPPBaselineToken.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Invoke-CIPPBaselineStandard.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPActivityTriggers/Public/Entrypoints/Activity Triggers/Baselines/Push-CIPPBaselineStandard.ps1')

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:Definition = [PSCustomObject]@{
        name                 = 'TestStd'; label = 'Test Standard'
        requiredCapabilities = @()
        variables            = [PSCustomObject]@{}
        read                 = [PSCustomObject]@{ cacheType = 'TestCache' }
        expected             = [PSCustomObject]@{ enabled = $true }
    }
    $script:EngineItem = @{
        TenantFilter = $script:Tenant; Standard = 'TestStd'; BaseName = 'TestStd'
        Variables = [PSCustomObject]@{}; Tiers = @(); AlertEnabled = $false
    }
}

Describe 'Invoke-CIPPBaselineStandard -GradeOnly' {
    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Get-CIPPAzDataTableEntity { @() }
        Mock Set-CIPPBaselineResult { }
        Mock Add-CIPPBaselineHistoryEvent { }
        Mock Send-CIPPBaselineAlert { }
        Mock Remove-CIPPAzDataTableEntity { }
        Mock Write-LogMessage { }
    }

    It 'returns the verdict and persists NOTHING - no history, no alignment, no alerts, no logs' {
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $true } }
        $Verdict = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'oneoff' -GradeOnly
        $Verdict.Compliant | Should -BeTrue
        Should -Invoke Set-CIPPBaselineResult -Times 0 -Exactly
        Should -Invoke Add-CIPPBaselineHistoryEvent -Times 0 -Exactly
        Should -Invoke Send-CIPPBaselineAlert -Times 0 -Exactly
        Should -Invoke Write-LogMessage -Times 0 -Exactly
    }

    It 'grades a still-stale cache non-compliant with the diff, still writing nothing' {
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $false } }
        $Verdict = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'oneoff' -GradeOnly
        $Verdict.Compliant | Should -BeFalse
        @($Verdict.Diff).Count | Should -BeGreaterThan 0
        Should -Invoke Set-CIPPBaselineResult -Times 0 -Exactly
    }

    It 'grades an EMPTY cache non-compliant so the caller retries honestly' {
        Mock New-CIPPDbRequest { @() }
        (Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'oneoff' -GradeOnly).Compliant | Should -BeFalse
    }

    It 'PasswordChangeAfterSecureSignIn grades a tenant without the preview property as off' {
        # Tenants where the preview has not landed return the Password configuration without
        # allowPasswordChangeAfterSecureSignIn. That is Microsoft's default (off), not a gap.
        $Real = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/Entra (AAD) Standards/PasswordChangeAfterSecureSignIn.json') -Raw | ConvertFrom-Json
        Mock Get-CIPPBaselineDefinition { $Real }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ authenticationMethodConfigurations = @([PSCustomObject]@{ id = 'Password'; state = 'enabled' }) } }
        $Item = $script:EngineItem + @{}
        $Item.Standard = $Item.BaseName = 'PasswordChangeAfterSecureSignIn'

        $Item.Variables = [PSCustomObject]@{ state = $false }
        (Invoke-CIPPBaselineStandard -Item $Item -Mode 'oneoff' -GradeOnly).Compliant | Should -BeTrue
        $Item.Variables = [PSCustomObject]@{ state = $true }
        (Invoke-CIPPBaselineStandard -Item $Item -Mode 'oneoff' -GradeOnly).Compliant | Should -BeFalse
    }

    It 'a verification that CRASHES returns null without overwriting the optimistic row' {
        Mock New-CIPPDbRequest { throw 'transient table outage' }
        Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'oneoff' -GradeOnly | Should -BeNullOrEmpty
        Should -Invoke Set-CIPPBaselineResult -Times 0 -Exactly
    }

    It 'control: the same fixture WITHOUT GradeOnly persists the result - quietness is the switch, not the harness' {
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $true } }
        $Result = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'compare'
        $Result.Compliant | Should -BeTrue
        Should -Invoke Set-CIPPBaselineResult -Times 1 -Exactly
    }
}

Describe 'Invoke-CIPPBaselineStandard pending verification' {
    BeforeEach {
        $script:Now = [int64]([datetimeoffset]::UtcNow.ToUnixTimeSeconds())
        $script:PendingPrior = [PSCustomObject]@{
            PartitionKey = $script:Tenant; RowKey = 'TestStd'; StandardName = 'TestStd'; Status = 'Compliant'
            PendingVerification = $true; LastRemediated = $script:Now - 60; LastRun = $script:Now - 60
        }
        $script:Persisted = $null
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Get-CIPPAzDataTableEntity { $script:PendingPrior }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $true } }
        Mock Set-CIPPBaselineResult { $script:Persisted = $Result }
        Mock Add-CIPPBaselineHistoryEvent { }
        Mock Send-CIPPBaselineAlert { }
        Mock Remove-CIPPAzDataTableEntity { }
        Mock Write-LogMessage { }
    }

    It 'leaves a pending row untouched while the cache predates the remediation' {
        Mock Get-CIPPDbItem { [PSCustomObject]@{ DataCount = 1; Timestamp = [datetimeoffset]::UtcNow.AddMinutes(-10) } }
        $Result = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'compare'
        $Result.Outcome | Should -Be 'Skipped-NoCache'
        $Result.Status | Should -Be 'Compliant'
        $Result.PendingVerification | Should -BeTrue
        Should -Invoke New-CIPPDbRequest -Times 0 -Exactly
        Should -Invoke Set-CIPPBaselineResult -Times 0 -Exactly
    }

    It 'grades and clears pending once the cache is newer than the remediation' {
        Mock Get-CIPPDbItem { [PSCustomObject]@{ DataCount = 1; Timestamp = [datetimeoffset]::UtcNow } }
        $Result = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'compare'
        $Result.Outcome | Should -Be 'Compliant'
        $script:Persisted.PendingVerification | Should -BeFalse
    }

    It 'a fresh cache that still drifts replaces the optimistic row with Drift' {
        Mock Get-CIPPDbItem { [PSCustomObject]@{ DataCount = 1; Timestamp = [datetimeoffset]::UtcNow } }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $false } }
        $Result = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'compare'
        $Result.Status | Should -Be 'Drift'
        $script:Persisted.PendingVerification | Should -BeFalse
    }

    It 'a forced run grades even while the cache is older' {
        Mock Get-CIPPDbItem { [PSCustomObject]@{ DataCount = 1; Timestamp = [datetimeoffset]::UtcNow.AddMinutes(-10) } }
        $null = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'compare' -Force
        Should -Invoke Set-CIPPBaselineResult -Times 1 -Exactly
    }

    It 'stops waiting a day after the remediation so a cache that never refreshes cannot hide drift' {
        $script:PendingPrior.LastRemediated = $script:Now - 90000
        Mock Get-CIPPDbItem { [PSCustomObject]@{ DataCount = 1; Timestamp = [datetimeoffset]::UtcNow.AddDays(-2) } }
        $null = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'compare'
        Should -Invoke Set-CIPPBaselineResult -Times 1 -Exactly
    }

    It 'an error during the verifying compare keeps the row pending' {
        Mock Get-CIPPDbItem { [PSCustomObject]@{ DataCount = 1; Timestamp = [datetimeoffset]::UtcNow } }
        Mock New-CIPPDbRequest { throw 'transient table outage' }
        $Result = Invoke-CIPPBaselineStandard -Item $script:EngineItem -Mode 'compare'
        $Result.Outcome | Should -Be 'Error'
        $script:Persisted.PendingVerification | Should -BeTrue
    }
}

Describe 'Invoke-CIPPBaselineStandard render option-unwrap' {
    BeforeEach {
        Mock Get-CIPPAzDataTableEntity { @() }
        Mock Set-CIPPBaselineResult { }
        Mock Add-CIPPBaselineHistoryEvent { }
        Mock Send-CIPPBaselineAlert { }
        Mock Write-LogMessage { }
    }

    It 'unwraps option objects and option arrays before splicing them into the spec' {
        # A declarative standard with picker variables: the saved values are wrappers
        # ({label, value}); the render must splice the VALUES, or the write ships
        # '@{label=...}' strings (single) or raw objects (arrays) to the API.
        Mock Get-CIPPBaselineDefinition { [PSCustomObject]@{
                name = 'RenderStd'; label = 'Render Standard'; requiredCapabilities = @(); variables = [PSCustomObject]@{}
                read = [PSCustomObject]@{ cacheType = 'TestCache' }
                expected = [PSCustomObject]@{ picked = '%MyPick%'; recipients = '%MyList%' }
            } }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ picked = 'one'; recipients = @('a@x.com', 'b@x.com') } }
        $Item = @{
            TenantFilter = $script:Tenant; Standard = 'RenderStd'; BaseName = 'RenderStd'
            Variables = [PSCustomObject]@{
                MyPick = [PSCustomObject]@{ label = 'Option One'; value = 'one' }
                MyList = @([PSCustomObject]@{ label = 'A'; value = 'a@x.com' }, [PSCustomObject]@{ label = 'B'; value = 'b@x.com' })
            }
            Tiers = @(); AlertEnabled = $false
        }
        $Result = Invoke-CIPPBaselineStandard -Item $Item -Mode 'compare'
        $Result.ExpectedValue.picked | Should -Be 'one'
        @($Result.ExpectedValue.recipients) | Should -Be @('a@x.com', 'b@x.com')
        $Result.Compliant | Should -BeTrue
    }

    It 'prepare hooks receive UNWRAPPED variables - direct interpolation gets the value, not the wrapper' {
        # Hooks read $Item.Variables directly (no render pass); a hook interpolating a
        # picker variable raw graded '@{label=...}' against every object and made the
        # whole tenant an offender.
        function Get-CIPPBaselineHookProbeState { param($Item, $TenantFilter)
            $script:HookSawVariable = $Item.Variables.MyPick
            @{ Expected = [PSCustomObject]@{ ok = $true }; Current = [PSCustomObject]@{ ok = $true } }
        }
        Mock Get-CIPPBaselineDefinition { [PSCustomObject]@{
                name = 'HookProbe'; label = 'Hook Probe'; requiredCapabilities = @(); variables = [PSCustomObject]@{}
                read = [PSCustomObject]@{ cacheType = 'TestCache' }
                prepare = 'Get-CIPPBaselineHookProbeState'
            } }
        $script:HookSawVariable = $null
        $Item = @{
            TenantFilter = $script:Tenant; Standard = 'HookProbe'; BaseName = 'HookProbe'
            Variables = @{ MyPick = [ordered]@{ label = 'Option One'; value = 'one' } }   # hashtable-shaped, as the durable pipeline delivers
            Tiers = @(); AlertEnabled = $false
        }
        $null = Invoke-CIPPBaselineStandard -Item $Item -Mode 'compare'
        $script:HookSawVariable | Should -Be 'one'
    }
}

Describe 'Invoke-CIPPBaselineGraphBulkSweep batch ids' {
    BeforeAll {
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineGraphBulkSweep.ps1')
        function New-GraphBulkRequest { param($tenantid, $Requests, $scope, $asapp, $Version) }
    }

    It 'every batch request carries a non-empty sequential id - Graph rejects empty ids outright' {
        # "$($Index++)" emits NOTHING in PowerShell, which shipped every request with an
        # empty id and failed every sweep with 'Id property cannot be empty'.
        $script:CapturedRequests = $null
        Mock New-GraphBulkRequest {
            $script:CapturedRequests = @($Requests)
            @($Requests | ForEach-Object { [PSCustomObject]@{ id = $_.id; status = 204 } })
        }
        $Remediate = [PSCustomObject]@{ writes = @([PSCustomObject]@{ method = 'PATCH'; uri = 'users/%id%'; body = [PSCustomObject]@{ accountEnabled = $false } }) }
        $Current = [PSCustomObject]@{ targets = @([PSCustomObject]@{ id = 'user-1' }, [PSCustomObject]@{ id = 'user-2' }) }
        Invoke-CIPPBaselineGraphBulkSweep -Remediate $Remediate -TenantFilter $script:Tenant -Current $Current
        @($script:CapturedRequests | ForEach-Object { "$($_.id)" }) | Should -Be @('0', '1')
        @($script:CapturedRequests)[1].url | Should -Be '/users/user-2'
    }
}

Describe 'Convert-CIPPBaselineResolvedEntity identity labels' {
    BeforeAll {
        . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Baselines/Convert-CIPPBaselineResolvedEntity.ps1')
        $script:InstanceDefs = @([PSCustomObject]@{ name = 'CATemplate'; label = 'Conditional Access Template'; instanceIdentity = 'caTemplate'; remediate = [PSCustomObject]@{ executor = 'CATemplate' } })
    }

    It 'unwraps an option-object identity from the inheritance instead of stringifying it' {
        # The stored inheritance carries the picker's {label, value} object; the label
        # suffix must be the value, never '@{label=...; value=...}'.
        $Entity = [PSCustomObject]@{
            PartitionKey = 'contoso.onmicrosoft.com'; RowKey = 'CATemplate~abc'; StandardName = 'CATemplate#abc'
            ExpectedValue = $null; Inheritance = (@(@{ effective = $true; value = @{ caTemplate = @{ label = 'CA003-Policy'; value = 'guid-1' } } }) | ConvertTo-Json -Depth 10)
            Status = 'Drift'
        }
        $Row = Convert-CIPPBaselineResolvedEntity -Entity $Entity -Definitions $script:InstanceDefs
        $Row.standardLabel | Should -Be 'Conditional Access Template - guid-1'
        $Row.standardLabel | Should -Not -Match '@\{'
    }
}

Describe 'Get-CIPPBaselineDisableInactiveUsersState exclusions' {
    BeforeAll {
        function Get-CIPPBaselineCacheRows { param($TenantFilter, $Type, $CollectorType, $CollectorArgs) }
        function Test-CIPPBaselineCacheCollected { param($TenantFilter, $Type) $true }
        function New-GraphGetRequest { param($uri, $tenantid, $AsApp, $scope) }
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineDisableInactiveUsersState.ps1')
    }

    It 'excluded accounts are never offenders - a breakglass account must not be sweep-disabled' {
        $Old = (Get-Date).AddDays(-400).ToUniversalTime().ToString('o')
        Mock New-CIPPDbRequest { @(
                [PSCustomObject]@{ id = 'u1'; userPrincipalName = 'breakglass@contoso.com'; userType = 'Member'; accountEnabled = $true; onPremisesSyncEnabled = $false; createdDateTime = $Old; signInActivity = [PSCustomObject]@{ lastSuccessfulSignInDateTime = $Old } }
                [PSCustomObject]@{ id = 'u2'; userPrincipalName = 'stale@contoso.com'; userType = 'Member'; accountEnabled = $true; onPremisesSyncEnabled = $false; createdDateTime = $Old; signInActivity = [PSCustomObject]@{ lastSuccessfulSignInDateTime = $Old } }
            ) }
        Mock New-GraphGetRequest { @() }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ days = 180; excludedUsers = @([PSCustomObject]@{ value = 'breakglass@contoso.com' }) } }
        $Prepared = Get-CIPPBaselineDisableInactiveUsersState -Item $Item -TenantFilter 'contoso.onmicrosoft.com'
        @($Prepared.Current.offenders) | Should -Be @('stale@contoso.com')
        @($Prepared.Current.targets | ForEach-Object { $_.id }) | Should -Be @('u2')
    }
}

Describe 'Invoke-CIPPBaselineExoPolicyRule extraPolicyParams' {
    BeforeAll {
        function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $useSystemMailbox) }
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineExoPolicyRule.ps1')
    }

    It 'merges hook-derived policy params over the rendered spec - grade and write share one derivation' {
        Mock New-ExoRequest { }
        $Remediate = [PSCustomObject]@{
            policyCmdlet = 'HostedContentFilterPolicy'; ruleCmdlet = 'HostedContentFilterRule'
            policyParams = [PSCustomObject]@{ SpamAction = 'Quarantine'; BulkThreshold = 7 }
            ruleParams   = [PSCustomObject]@{ Priority = 0 }
        }
        $Current = [PSCustomObject]@{
            policyName = 'CIPP Spam Policy'; policyExists = $true; ruleName = 'CIPP Spam Policy'; ruleExists = $true
            ruleLinkedPolicy = 'CIPP Spam Policy'; acceptedDomains = @('contoso.com'); skipRule = $false
            extraPolicyParams = [PSCustomObject]@{ MarkAsSpamFramesInHtml = 'On'; BulkThreshold = 9 }
        }
        Invoke-CIPPBaselineExoPolicyRule -Remediate $Remediate -TenantFilter 'contoso.onmicrosoft.com' -Current $Current
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'Set-HostedContentFilterPolicy' -and
            $cmdParams.MarkAsSpamFramesInHtml -eq 'On' -and
            $cmdParams.BulkThreshold -eq 9 -and
            $cmdParams.SpamAction -eq 'Quarantine'
        }
    }
}

Describe 'Invoke-CIPPBaselineEnableFIDO2 passkey profile normalization' {
    BeforeAll {
        function New-GraphGetRequest { param($uri, $tenantid, $AsApp) }
        function New-GraphPostRequest { param($uri, $tenantid, $type, $body, $AsApp, $ContentType) }
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineEnableFIDO2.ps1')
    }

    It 'gives profiles missing keyRestrictions the neutral shape before the PATCH - Graph validates the whole config' {
        Mock New-GraphGetRequest { [PSCustomObject]@{
                state = 'disabled'; isAttestationEnforced = $false; isSelfServiceRegistrationAllowed = $false
                passkeyProfiles = @(
                    [PSCustomObject]@{ displayName = 'Legacy'; },
                    [PSCustomObject]@{ displayName = 'Modern'; keyRestrictions = [PSCustomObject]@{ isEnforced = $true; enforcementType = 'allow'; aaGuids = @('g1') } }
                )
            } }
        Mock New-GraphPostRequest { }
        Invoke-CIPPBaselineEnableFIDO2 -Remediate ([PSCustomObject]@{}) -TenantFilter 'contoso.onmicrosoft.com' -Current $null
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
            $type -eq 'PATCH' -and $AsApp -eq $true -and
            ($body | ConvertFrom-Json).state -eq 'enabled' -and
            @(($body | ConvertFrom-Json).passkeyProfiles)[0].keyRestrictions.isEnforced -eq $false -and
            @(($body | ConvertFrom-Json).passkeyProfiles)[1].keyRestrictions.enforcementType -eq 'allow'
        }
    }

    It 'aligns the top-level attestation flag with a default profile that DISABLES attestation - Graph rejects disagreement' {
        Mock New-GraphGetRequest { [PSCustomObject]@{
                state = 'disabled'; isAttestationEnforced = $false; isSelfServiceRegistrationAllowed = $true
                defaultPasskeyProfile = 'p-default'
                passkeyProfiles = @(
                    [PSCustomObject]@{ id = 'p-default'; name = 'Default'; attestationEnforcement = 'disabled'; keyRestrictions = [PSCustomObject]@{ isEnforced = $false; enforcementType = 'allow'; aaGuids = @() } }
                )
            } }
        Mock New-GraphPostRequest { }
        Invoke-CIPPBaselineEnableFIDO2 -Remediate ([PSCustomObject]@{}) -TenantFilter 'contoso.onmicrosoft.com' -Current $null
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
            ($body | ConvertFrom-Json).state -eq 'enabled' -and
            ($body | ConvertFrom-Json).isAttestationEnforced -eq $false
        }
    }

    It 'aligns with the DEFAULT profile, not the first one in the list' {
        Mock New-GraphGetRequest { [PSCustomObject]@{
                state = 'disabled'; isAttestationEnforced = $false; isSelfServiceRegistrationAllowed = $true
                defaultPasskeyProfile = 'p-2'
                passkeyProfiles = @(
                    [PSCustomObject]@{ id = 'p-1'; attestationEnforcement = 'disabled'; keyRestrictions = [PSCustomObject]@{ isEnforced = $false; enforcementType = 'allow'; aaGuids = @() } }
                    [PSCustomObject]@{ id = 'p-2'; attestationEnforcement = 'enforced'; keyRestrictions = [PSCustomObject]@{ isEnforced = $false; enforcementType = 'allow'; aaGuids = @() } }
                )
            } }
        Mock New-GraphPostRequest { }
        Invoke-CIPPBaselineEnableFIDO2 -Remediate ([PSCustomObject]@{}) -TenantFilter 'contoso.onmicrosoft.com' -Current $null
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
            ($body | ConvertFrom-Json).isAttestationEnforced -eq $true
        }
    }

    It 'keeps the classic write on a profile-less tenant: attestation enforced' {
        Mock New-GraphGetRequest { [PSCustomObject]@{
                state = 'disabled'; isAttestationEnforced = $false; isSelfServiceRegistrationAllowed = $false
                passkeyProfiles = @()
            } }
        Mock New-GraphPostRequest { }
        Invoke-CIPPBaselineEnableFIDO2 -Remediate ([PSCustomObject]@{}) -TenantFilter 'contoso.onmicrosoft.com' -Current $null
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
            ($body | ConvertFrom-Json).isAttestationEnforced -eq $true
        }
    }
}

Describe 'Get-CIPPBaselineDetectCADriftState SharePoint side-effect policies' {
    BeforeAll {
        function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
        function Get-CIPPBaselineWorkItems { param($TenantFilter) }
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineDetectCADriftState.ps1')
    }
    BeforeEach {
        Mock Get-CIPPAzDataTableEntity { @() }
        Mock Get-CIPPDbItem { [PSCustomObject]@{ RowKey = 'X-Count'; DataCount = 2 } }
        Mock New-CIPPDbRequest { @(
                [PSCustomObject]@{ displayName = '[SharePoint admin center]Use app-enforced Restrictions for browser access - 2026/08/17'; state = 'enabled'; id = 'sp-1' }
                [PSCustomObject]@{ displayName = 'Rogue Admin Policy'; state = 'enabled'; id = 'rogue-1' }
            ) }
    }

    It 'does not flag [SharePoint admin center] policies when an unmanaged-device access standard applies' {
        # unmanagedSync/OWAAttachmentRestrictions turn on app-enforced restrictions, and
        # SharePoint auto-creates these CA policies - a managed side-effect, not drift.
        Mock Get-CIPPBaselineWorkItems { @([PSCustomObject]@{ BaseName = 'unmanagedSync'; Variables = [PSCustomObject]@{} }) }
        $Prepared = Get-CIPPBaselineDetectCADriftState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter 'contoso.onmicrosoft.com'
        @($Prepared.Current.PSObject.Properties.Name) | Should -Not -Contain '[SharePoint admin center]Use app-enforced Restrictions for browser access - 2026/08/17'
        @($Prepared.Current.PSObject.Properties.Name) | Should -Contain 'Rogue Admin Policy'
    }

    It 'still flags [SharePoint admin center] policies when NO access standard applies - then somebody clicked the portal' {
        Mock Get-CIPPBaselineWorkItems { @() }
        $Prepared = Get-CIPPBaselineDetectCADriftState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter 'contoso.onmicrosoft.com'
        @($Prepared.Current.PSObject.Properties.Name) | Should -Contain '[SharePoint admin center]Use app-enforced Restrictions for browser access - 2026/08/17'
    }
}

Describe 'Push-CIPPBaselineStandard deferred verification' {
    BeforeEach {
        Mock Set-CippBaselineRunContext { }
        Mock Set-CippUserAgentContext { }
        Mock Set-CIPPDBCacheTestCache { }
        Mock Add-CIPPAzDataTableEntity { }
        Mock Invoke-CIPPBaselineStandard { [PSCustomObject]@{ Remediated = $true; CacheType = @('TestCache') } }
        $script:PushItem = @{
            RunId = 'run-1'; Mode = 'oneoff'; TriggeredBy = 'operator@contoso.com'
            Item  = @{ TenantFilter = $script:Tenant; Standard = 'TestStd'; BaseName = 'TestStd'; TemplateId = 'tpl-1' }
        }
    }

    It 'attributes its outbound requests to the baseline template' {
        $null = Push-CIPPBaselineStandard -Item $script:PushItem
        Should -Invoke Set-CippUserAgentContext -Times 1 -Exactly -ParameterFilter { $Source -eq 'baseline' -and $TemplateId -eq 'tpl-1' }
    }

    It 'a <Mode> remediation returns impact records with its standard and never refreshes inline' -ForEach @(@{ Mode = 'oneoff' }, @{ Mode = 'run' }) {
        $script:PushItem.Mode = $Mode
        $Records = @(Push-CIPPBaselineStandard -Item $script:PushItem)
        $Records.Count | Should -Be 1
        $Records[0].CacheType | Should -Be 'TestCache'
        $Records[0].Standard | Should -Be 'TestStd'
        Should -Invoke Set-CIPPDBCacheTestCache -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }
}

Describe 'Compare-CIPPIntuneObject type tolerance' {
    # The alignment cache stores values through a JSON round-trip, which collapses a
    # single-element array to its scalar and widens int to long. The comparator's type
    # gate reported those as drift with IDENTICAL display values on both sides
    # (SharePointMassDeletionAlert NotifyUser on prod). Wrapper and width differences
    # are not value differences; real mismatches still report.

    It 'treats a single-element array and its equal scalar as compliant' {
        $Ref = [PSCustomObject]@{ NotifyUser = @('bla@bla.com') }
        $Dif = [PSCustomObject]@{ NotifyUser = 'bla@bla.com' }
        @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ }) | Should -BeNullOrEmpty
    }

    It 'treats a scalar expected against a single-element array current as compliant' {
        $Ref = [PSCustomObject]@{ NotifyUser = 'bla@bla.com' }
        $Dif = [PSCustomObject]@{ NotifyUser = @('bla@bla.com') }
        @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ }) | Should -BeNullOrEmpty
    }

    It 'still reports a single-element array against a DIFFERENT scalar' {
        $Ref = [PSCustomObject]@{ NotifyUser = @('a@b.com') }
        $Dif = [PSCustomObject]@{ NotifyUser = 'c@d.com' }
        $Diff = @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ })
        $Diff.Count | Should -Be 1
        $Diff[0].Property | Should -Be 'NotifyUser'
    }

    It 'reports a multi-element array against a scalar as a real difference' {
        $Ref = [PSCustomObject]@{ NotifyUser = @('a@b.com', 'c@d.com') }
        $Dif = [PSCustomObject]@{ NotifyUser = 'a@b.com' }
        $Diff = @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ })
        $Diff.Count | Should -Be 1
        $Diff[0].ExpectedValue | Should -Be 'a@b.com, c@d.com'
    }

    It 'treats int and long of the same value as compliant' {
        $Ref = [PSCustomObject]@{ timeWindow = [int]60 }
        $Dif = [PSCustomObject]@{ timeWindow = [long]60 }
        @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ }) | Should -BeNullOrEmpty
    }

    It 'still reports differing numbers across integer widths' {
        $Ref = [PSCustomObject]@{ timeWindow = [int]60 }
        $Dif = [PSCustomObject]@{ timeWindow = [long]90 }
        $Diff = @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ })
        $Diff.Count | Should -Be 1
    }

    It 'still reports a genuine type mismatch' {
        $Ref = [PSCustomObject]@{ enabled = 'true' }
        $Dif = [PSCustomObject]@{ enabled = $true }
        $Diff = @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ })
        $Diff.Count | Should -Be 1
    }

    It 'still reports a number against a numeric STRING - only number-vs-number coerces' {
        $Ref = [PSCustomObject]@{ timeWindow = [int]60 }
        $Dif = [PSCustomObject]@{ timeWindow = '60' }
        $Diff = @(Compare-CIPPIntuneObject -ReferenceObject $Ref -DifferenceObject $Dif | Where-Object { $_ })
        $Diff.Count | Should -Be 1
    }
}

Describe 'Invoke-CIPPBaselineStandard remediation alerting and write failures' {
    BeforeAll {
        function Get-CippException { param($Exception) [PSCustomObject]@{ Message = "$($Exception.Exception.Message)"; RawError = 'body' } }
        function Invoke-CIPPBaselineTestWrite { param($Remediate, $TenantFilter, $Current) }

        # checkBeforeRun:false - the engine writes on EVERY run, compliant or not.
        $script:WriteAlwaysDefinition = [PSCustomObject]@{
            name                 = 'WriteAlways'; label = 'Write Always Standard'
            requiredCapabilities = @(); variables = [PSCustomObject]@{}
            checkBeforeRun       = $false
            read                 = [PSCustomObject]@{ cacheType = 'TestCache' }
            expected             = [PSCustomObject]@{ enabled = $true }
            remediate            = [PSCustomObject]@{ executor = 'TestWrite' }
        }
        $script:WriteAlwaysItem = @{
            TenantFilter = $script:Tenant; Standard = 'WriteAlways'; BaseName = 'WriteAlways'
            Variables = [PSCustomObject]@{}; Tiers = @()
            AlertEnabled = $true; AlertOnRemediate = $true; RemediateEnabled = $true
        }
        $script:PriorRow = {
            param($Status)
            [PSCustomObject]@{ PartitionKey = $script:Tenant; RowKey = 'WriteAlways'; StandardName = 'WriteAlways'; Status = $Status; LastRun = 1 }
        }
    }

    BeforeEach {
        $script:Persisted = $null
        Mock Get-CIPPBaselineDefinition { $script:WriteAlwaysDefinition }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $true } }
        Mock Invoke-CIPPBaselineTestWrite { }
        Mock Set-CIPPBaselineResult { $script:Persisted = $Result }
        Mock Add-CIPPBaselineHistoryEvent { }
        Mock Send-CIPPBaselineAlert { }
        Mock Remove-CIPPAzDataTableEntity { }
        Mock Write-LogMessage { }
    }

    It 'a steady-state write-always standard already Compliant does NOT re-alert every run' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Compliant') }
        $Result = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        Should -Invoke Invoke-CIPPBaselineTestWrite -Times 1 -Exactly
        $Result.Outcome | Should -Be 'Remediated'
        $Result.Status | Should -Be 'Compliant'
        $Result.AlertEvent | Should -BeNullOrEmpty
        Should -Invoke Send-CIPPBaselineAlert -Times 0 -Exactly
    }

    It 'an executor that reports Changed=$false records Compliant, not Remediated, and never alerts' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Drift') }
        Mock Invoke-CIPPBaselineTestWrite { [PSCustomObject]@{ Changed = $false } }
        $Result = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        Should -Invoke Invoke-CIPPBaselineTestWrite -Times 1 -Exactly
        $Result.Outcome | Should -Be 'Compliant'
        $Result.Status | Should -Be 'Compliant'
        $Result.Remediated | Should -Not -Be $true
        $Result.AlertEvent | Should -BeNullOrEmpty
        Should -Invoke Send-CIPPBaselineAlert -Times 0 -Exactly
        Should -Invoke Write-LogMessage -Times 0 -Exactly -ParameterFilter { $message -like 'Successfully changed*' }
    }

    It 'logs the previous value alongside the new one when it changes a drifted setting' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Drift') }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $false } }
        $null = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter {
            $message -like 'Successfully changed "Write Always Standard" from {"enabled":false} to {"enabled":true} - Run *'
        }
    }

    It 'a rewrite of an already compliant setting logs no previous value' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Compliant') }
        $null = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter {
            $message -like 'Successfully changed "Write Always Standard" to {"enabled":true} - Run *'
        }
    }

    It 'alerts on the transition INTO remediation - a drifted prior still fires once' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Drift') }
        $Result = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        $Result.AlertEvent | Should -Be 'Remediated'
        Should -Invoke Send-CIPPBaselineAlert -Times 1 -Exactly
    }

    It 'an operator-triggered fix does not raise the "fixed automatically" alert' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Drift') }
        $Result = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'oneoff' -TriggeredBy 'operator@contoso.com' -Force
        $Result.Outcome | Should -Be 'Remediated'
        $Result.AlertEvent | Should -BeNullOrEmpty
        Should -Invoke Send-CIPPBaselineAlert -Times 0 -Exactly
    }

    It 'alerts on first sight, where there is no prior row at all' {
        Mock Get-CIPPAzDataTableEntity { @() }
        $Result = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        $Result.AlertEvent | Should -Be 'Remediated'
        Should -Invoke Send-CIPPBaselineAlert -Times 1 -Exactly
    }

    It 'a failed write persists Error, not Drift with an empty diff, and never alerts' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Drift') }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $false } }
        Mock Invoke-CIPPBaselineTestWrite { throw 'Request failed with status code Forbidden' }
        $Result = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        $Result.Outcome | Should -Be 'Error'
        $Result.Status | Should -Be 'Error'
        $Result.AlertEvent | Should -BeNullOrEmpty
        $script:Persisted.Status | Should -Be 'Error'
        Should -Invoke Send-CIPPBaselineAlert -Times 0 -Exactly
    }

    It 'a failed write carries the exception detail as LogData so the response body survives' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Drift') }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $false } }
        Mock Invoke-CIPPBaselineTestWrite { throw 'Request failed with status code Forbidden' }
        $null = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter {
            $Sev -eq 'Error' -and $message -like 'Failed to change*' -and $null -ne $LogData
        }
    }

    It 'a failed write keeps a pending deny - an operator order outlives the failure' {
        Mock Get-CIPPAzDataTableEntity { @(& $script:PriorRow 'Denied - Remediate Pending') }
        Mock New-CIPPDbRequest { [PSCustomObject]@{ enabled = $false } }
        Mock Invoke-CIPPBaselineTestWrite { throw 'Request failed with status code Forbidden' }
        $Result = Invoke-CIPPBaselineStandard -Item $script:WriteAlwaysItem -Mode 'run'
        $Result.Outcome | Should -Be 'Error'
        $Result.Status | Should -Be 'Denied - Remediate Pending'
    }
}
