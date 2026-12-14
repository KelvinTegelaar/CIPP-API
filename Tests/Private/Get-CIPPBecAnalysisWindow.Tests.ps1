BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:OriginalRoot = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Get-CIPPBecAnalysisWindow.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Reporting/Format-CippReportDate.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Get-CIPPBecHeuristics.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Get-CIPPBecScore.ps1')
    $script:Heuristics = Get-CIPPBecHeuristics
}

AfterAll {
    $env:CIPPRootPath = $script:OriginalRoot
}

Describe 'Get-CIPPBecAnalysisWindow' {
    It 'reads an hour preset as hours' {
        $W = Get-CIPPBecAnalysisWindow -Results ([pscustomobject]@{ AnalysisWindowDays = 1; AnalysisWindowKind = 'Hours'; AnalysisWindowStart = '2026-12-02T10:00:00Z'; AnalysisWindowEnd = '2026-12-02T14:00:00Z'; ExtractedAt = '2026-12-02T14:05:00Z' })
        $W.Label | Should -Be 'Last 4 hours'
        $W.Phrase | Should -Be 'in the last 4 hours'
        $W.Start | Should -Be ([datetime]::new(2026, 12, 2, 10, 0, 0, [DateTimeKind]::Utc))
        $W.End | Should -Be ([datetime]::new(2026, 12, 2, 14, 0, 0, [DateTimeKind]::Utc))
    }

    It 'reads a day preset as days, singular for one' {
        (Get-CIPPBecAnalysisWindow -Results ([pscustomobject]@{ AnalysisWindowDays = 7; AnalysisWindowKind = 'Days'; ExtractedAt = '2026-12-02T14:00:00Z' })).Label | Should -Be 'Last 7 days'
        (Get-CIPPBecAnalysisWindow -Results ([pscustomobject]@{ AnalysisWindowDays = 1; ExtractedAt = '2026-12-02T14:00:00Z' })).Phrase | Should -Be 'in the last 1 day'
    }

    It 'writes a custom range as en-GB dates in the given zone, with the clamp reason' {
        $Results = [pscustomobject]@{ AnalysisWindowDays = 2; AnalysisWindowKind = 'Custom'; AnalysisWindowStart = '2026-12-01T14:30:00Z'; AnalysisWindowEnd = '2026-12-02T09:00:00Z'; AnalysisWindowNote = 'Directory audit logs only go back 7 days and sign-in logs are unavailable: this tenant has no Entra ID P1/P2 license' }
        $W = Get-CIPPBecAnalysisWindow -Results $Results
        $W.Label | Should -Be 'Dec 1, 2026, 02:30 PM to Dec 2, 2026, 09:00 AM'
        $W.Phrase | Should -Be 'between Dec 1, 2026, 02:30 PM and Dec 2, 2026, 09:00 AM'
        $W.Note | Should -Match 'only go back 7 days'
        $Zone = [TimeZoneInfo]::CreateCustomTimeZone('Plus2', [timespan]::FromHours(2), 'Plus2', 'Plus2')
        (Get-CIPPBecAnalysisWindow -Results $Results -TimeZone $Zone).Label | Should -Be 'Dec 1, 2026, 04:30 PM to Dec 2, 2026, 11:00 AM'
    }

    It 'falls back to AnalysisWindowDays before ExtractedAt for an older run without the exact window' {
        $W = Get-CIPPBecAnalysisWindow -Results ([pscustomobject]@{ AnalysisWindowDays = 14; ExtractedAt = '2026-08-20T12:00:00Z' })
        $W.Start | Should -Be ([datetime]::new(2026, 8, 6, 12, 0, 0, [DateTimeKind]::Utc))
        $W.End | Should -Be ([datetime]::new(2026, 8, 20, 12, 0, 0, [DateTimeKind]::Utc))
        $W.Kind | Should -Be 'Days'
        $W.Label | Should -Be 'Last 14 days'
        $W.Note | Should -BeNullOrEmpty
        (Get-CIPPBecAnalysisWindow -Results ([pscustomobject]@{ ExtractedAt = '2026-08-20T12:00:00Z' }) -DefaultDays 7).Days | Should -Be 7
    }
}

Describe 'Get-CIPPBecScore analysis window' {
    BeforeAll {
        function New-ScoreResults([hashtable]$Extra) {
            $Base = @{ ExtractedAt = '2026-12-02T14:05:00Z'; AnalysisWindowDays = 1; MFADevices = @([pscustomobject]@{ createdDateTime = '2026-12-02T08:00:00Z' }) }
            foreach ($Key in $Extra.Keys) { $Base[$Key] = $Extra[$Key] }
            [pscustomobject]$Base
        }
        $script:Recent = { param($Score) ($Score.Breakdown | Where-Object { $_.Signal -eq 'RecentMfaMethods' }).Applied }
    }

    It 'counts an item only inside the exact start and end of the run' {
        # registered at 08:00, the 4-hour window runs 10:00-14:00
        $Hours = New-ScoreResults @{ AnalysisWindowKind = 'Hours'; AnalysisWindowStart = '2026-12-02T10:00:00Z'; AnalysisWindowEnd = '2026-12-02T14:00:00Z' }
        & $script:Recent (Get-CIPPBecScore -Results $Hours -Heuristics $script:Heuristics) | Should -BeFalse
        # a custom range ending before the registration
        $Before = New-ScoreResults @{ AnalysisWindowKind = 'Custom'; AnalysisWindowStart = '2026-12-01T00:00:00Z'; AnalysisWindowEnd = '2026-12-02T07:00:00Z' }
        & $script:Recent (Get-CIPPBecScore -Results $Before -Heuristics $script:Heuristics) | Should -BeFalse
        $Around = New-ScoreResults @{ AnalysisWindowKind = 'Custom'; AnalysisWindowStart = '2026-12-02T07:00:00Z'; AnalysisWindowEnd = '2026-12-02T09:00:00Z' }
        & $script:Recent (Get-CIPPBecScore -Results $Around -Heuristics $script:Heuristics) | Should -BeTrue
    }

    It 'falls back to ExtractedAt minus AnalysisWindowDays for an older run' {
        & $script:Recent (Get-CIPPBecScore -Results (New-ScoreResults @{}) -Heuristics $script:Heuristics) | Should -BeTrue
    }
}
