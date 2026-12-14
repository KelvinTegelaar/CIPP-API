BeforeAll {
    . (Join-Path $PSScriptRoot '..\..\Modules\CIPPCore\Public\Tools\Reporting\Format-CippReportDate.ps1')
    . (Join-Path $PSScriptRoot '..\..\Modules\CIPPCore\Public\Tools\Reporting\Get-CippReportDateFormat.ps1')
    function Get-CIPPBrandingSettings { $script:Settings }
    function Get-CIPPBrandingPreset { param($Id, [switch]$SkipImageData) $script:Presets[$Id] }
    $script:Settings = @{ dateFormat = 'MMMM D, YYYY' }
    $script:Presets = @{ p1 = @{ dateFormat = 'YYYY-MM-DD' } }
    $script:Date = [datetime]'2026-12-04T15:07:00'
}

Describe 'Format-CippReportDate' {
    It 'prints <Style> as <Expected> for <Format>' -ForEach @(
        @{ Format = 'D MMMM YYYY'; Style = 'Long'; Expected = '4 December 2026' }
        @{ Format = 'D MMMM YYYY'; Style = 'Medium'; Expected = '4 Dec 2026' }
        @{ Format = 'D MMMM YYYY'; Style = 'Short'; Expected = '04/12/2026' }
        @{ Format = 'D MMMM YYYY'; Style = 'DateTime'; Expected = '4 Dec 2026, 15:07' }
        @{ Format = 'D MMMM YYYY'; Style = 'MonthDay'; Expected = '4 Dec' }
        @{ Format = 'MMMM D, YYYY'; Style = 'Long'; Expected = 'December 4, 2026' }
        @{ Format = 'MMMM D, YYYY'; Style = 'Short'; Expected = '12/4/2026' }
        @{ Format = 'MMMM D, YYYY'; Style = 'DateTime'; Expected = 'Dec 4, 2026, 03:07 PM' }
        @{ Format = 'MMMM D, YYYY'; Style = 'LongMonthDay'; Expected = 'December 4' }
        @{ Format = 'YYYY-MM-DD'; Style = 'Long'; Expected = '2026-12-04' }
        @{ Format = 'YYYY-MM-DD'; Style = 'DateTime'; Expected = '2026-12-04 15:07' }
        @{ Format = 'YYYY-MM-DD'; Style = 'MonthDay'; Expected = '12-04' }
        @{ Format = 'DD.MM.YYYY'; Style = 'Long'; Expected = '04.12.2026' }
        @{ Format = 'DD.MM.YYYY'; Style = 'Short'; Expected = '04.12.2026' }
        @{ Format = 'DD.MM.YYYY'; Style = 'MonthDay'; Expected = '04.12' }
        @{ Format = 'MM/DD/YY'; Style = 'LongDateTime'; Expected = '12/04/26 03:07 PM' }
        @{ Format = 'YYYY MMM D'; Style = 'Short'; Expected = '2026-12-04' }
    ) {
        Format-CippReportDate -Date $script:Date -Style $Style -DateFormat $Format | Should -Be $Expected
    }

    It 'defaults to day-first' {
        Format-CippReportDate -Date $script:Date | Should -Be '4 December 2026'
    }
}

Describe 'Get-CippReportDateFormat' {
    It 'reads the saved branding' { Get-CippReportDateFormat | Should -Be 'MMMM D, YYYY' }
    It 'prefers the preset' { Get-CippReportDateFormat -BrandingPresetId 'p1' | Should -Be 'YYYY-MM-DD' }
    It 'falls back to the saved branding for an unknown preset' { Get-CippReportDateFormat -BrandingPresetId 'nope' | Should -Be 'MMMM D, YYYY' }
    It 'falls back to day-first for <Value>' -ForEach @(
        @{ Value = '' }, @{ Value = 'dmy' }, @{ Value = 'YYYY-MM' }, @{ Value = 'DD/mm/YYYY' }, @{ Value = 'D MMMM YYYY HH:mm' }
        @{ Value = "D 'x' MMMM YYYY" }, @{ Value = 'DDD MM YYYY' }, @{ Value = 'D MMMM YYYY D MMMM YYYY D MMMM YYYY' }
    ) {
        Get-CippReportDateFormat -Branding @{ dateFormat = $Value } | Should -Be 'D MMMM YYYY'
    }
}
