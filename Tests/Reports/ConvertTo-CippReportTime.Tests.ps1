BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'ConvertTo-CippReportTime.ps1' | Select-Object -First 1 -ExpandProperty FullName)
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Format-CippReportDate.ps1' | Select-Object -First 1 -ExpandProperty FullName)
}

Describe 'ConvertTo-CippReportTime' {
    BeforeEach { $script:SavedZone = $env:CIPP_TIMEZONE }
    AfterEach { $env:CIPP_TIMEZONE = $script:SavedZone }

    It 'moves a UTC moment into the instance timezone, across the date line' {
        $env:CIPP_TIMEZONE = 'Pacific/Auckland'
        Format-CippReportDate -Date (ConvertTo-CippReportTime -Value '2026-12-07T22:00:00Z') -Style DateTime | Should -Be '8 Dec 2026, 11:00'
        $env:CIPP_TIMEZONE = 'America/Los_Angeles'
        Format-CippReportDate -Date (ConvertTo-CippReportTime -Value '2026-12-07T02:00:00Z') -Style DateTime | Should -Be '6 Dec 2026, 18:00'
    }

    It 'reads <Kind> the same way' -ForEach @(
        @{ Kind = 'text without an offset'; Value = '2026-12-07T22:00:00' }
        @{ Kind = 'a UTC DateTime'; Value = [datetime]::new(2026, 12, 7, 22, 0, 0, [DateTimeKind]::Utc) }
        @{ Kind = 'a DateTimeOffset'; Value = [DateTimeOffset]::new(2026, 12, 8, 0, 0, 0, [timespan]::FromHours(2)) }
    ) {
        $env:CIPP_TIMEZONE = 'Pacific/Auckland'
        (ConvertTo-CippReportTime -Value $Value).ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-12-08 11:00'
    }

    It 'stays on UTC when no timezone or an unknown one is configured' {
        $env:CIPP_TIMEZONE = $null
        (ConvertTo-CippReportTime -Value '2026-12-07T22:00:00Z').ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-12-07 22:00'
        $env:CIPP_TIMEZONE = 'Not/AZone'
        (ConvertTo-CippReportTime -Value '2026-12-07T22:00:00Z').ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-12-07 22:00'
    }

    It 'returns nothing for a value that is not a date' {
        ConvertTo-CippReportTime -Value 'never' | Should -BeNullOrEmpty
        ConvertTo-CippReportTime -Value '' | Should -BeNullOrEmpty
        ConvertTo-CippReportTime -Value $null | Should -BeNullOrEmpty
    }
}
