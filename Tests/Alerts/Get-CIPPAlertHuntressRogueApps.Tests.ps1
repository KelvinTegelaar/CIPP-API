# Pester tests for Get-CIPPAlertHuntressRogueApps
# Covers matching against the CIPP rogue app list, the single empty call when nothing matches,
# the Ignore Disabled Apps option, and that a failed lookup never reports "clear".

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AlertPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CIPPAlertHuntressRogueApps.ps1' -File -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $AlertPath) { throw 'Could not locate Get-CIPPAlertHuntressRogueApps.ps1 under Modules/' }

    # The real Config/MaliciousApps.json is read through $env:CIPPRootPath.
    $env:CIPPRootPath = $RepoRoot

    function Invoke-RestMethod { param($Uri, $ErrorAction) }
    function New-GraphBulkRequest { param($Requests, $tenantid) }
    function Write-AlertTrace { param($cmdletName, $tenantFilter, $data) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = $Exception } }

    . $AlertPath

    $script:CippApps = @((Get-Content -Raw (Join-Path $RepoRoot 'Config/MaliciousApps.json') | ConvertFrom-Json).applications)
    $script:CippApp = $script:CippApps | Where-Object { $_.appId -eq '77468577-4f6e-40e7-b745-11d3d0c28095' } | Select-Object -First 1

    function script:New-Principals {
        param([string[]]$AppIds, [bool]$Enabled = $true)
        $Values = foreach ($Id in $AppIds) {
            [pscustomobject]@{ id = "sp-$Id"; appId = $Id; appDisplayName = "SP $Id"; accountEnabled = $Enabled; createdDateTime = '2026-01-01T00:00:00Z' }
        }
        @([pscustomobject]@{ id = '0'; status = 200; body = [pscustomobject]@{ value = @($Values) } })
    }
}

Describe 'Get-CIPPAlertHuntressRogueApps' {
    BeforeEach {
        $script:Alerted = $null
        $script:Sent = $null
        Mock -CommandName Write-AlertTrace -MockWith { param($cmdletName, $tenantFilter, $data) $script:Alerted = $data }
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Invoke-RestMethod -MockWith { }
        Mock -CommandName New-GraphBulkRequest -MockWith { param($Requests, $tenantid) $script:Sent = $Requests; script:New-Principals -AppIds @($script:CippApp.appId) }
    }

    It 'looks up every app on the CIPP list without calling an external feed' {
        Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke -CommandName Invoke-RestMethod -Times 0
        $Queried = foreach ($Request in $script:Sent) { [regex]::Matches($Request.url, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value } }
        $Expected = @($script:CippApps.appId | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object -Unique)
        @($Queried | Sort-Object -Unique) | Should -Be $Expected
    }

    It 'reconciles once with empty data when no rogue app is present' {
        Mock -CommandName New-GraphBulkRequest -MockWith { script:New-Principals -AppIds @() }

        Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke -CommandName Write-AlertTrace -Times 1 -Exactly
        @($script:Alerted) | Should -BeNullOrEmpty
    }

    It 'describes a match from the CIPP list' {
        Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com'

        $Row = @($script:Alerted)[0]
        $Row.'Id' | Should -BeExactly "sp-$($script:CippApp.appId)"
        $Row.'App Name' | Should -BeExactly $script:CippApp.name
        $Row.'App Id' | Should -BeExactly $script:CippApp.appId
        $Row.'Description' | Should -Not -BeNullOrEmpty
    }

    It 'matches an app id regardless of case' {
        Mock -CommandName New-GraphBulkRequest -MockWith { script:New-Principals -AppIds @($script:CippApp.appId.ToUpperInvariant()) }

        Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com'

        @($script:Alerted)[0].'App Name' | Should -BeExactly $script:CippApp.name
    }

    It 'skips disabled apps when Ignore Disabled Apps is set' {
        Mock -CommandName New-GraphBulkRequest -MockWith { script:New-Principals -AppIds @($script:CippApp.appId) -Enabled $false }

        Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com' -InputValue $true

        Should -Invoke -CommandName Write-AlertTrace -Times 1 -Exactly
        @($script:Alerted) | Should -BeNullOrEmpty
    }

    It 'reports disabled apps when Ignore Disabled Apps is not set' {
        Mock -CommandName New-GraphBulkRequest -MockWith { script:New-Principals -AppIds @($script:CippApp.appId) -Enabled $false }

        Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com'

        @($script:Alerted).Count | Should -Be 1
    }

    It 'does not report clear when a lookup fails' {
        Mock -CommandName New-GraphBulkRequest -MockWith {
            @([pscustomobject]@{ id = '0'; status = 403; body = [pscustomobject]@{ error = [pscustomobject]@{ message = 'Forbidden' } } })
        }

        { Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com' } | Should -Not -Throw
        Should -Invoke -CommandName Write-AlertTrace -Times 0
        Should -Invoke -CommandName Write-LogMessage -Times 1 -Exactly
    }

    It 'does not report clear when the bulk request throws' {
        Mock -CommandName New-GraphBulkRequest -MockWith { throw 'Graph is down' }

        { Get-CIPPAlertHuntressRogueApps -TenantFilter 'contoso.onmicrosoft.com' } | Should -Not -Throw
        Should -Invoke -CommandName Write-AlertTrace -Times 0
    }
}
