# Pester tests for [CIPP.Reporting.ReportFonts]: which uploaded font files the PDF renderer accepts, and
# the registry the branding's headingFont / bodyFont keys are resolved against. Every fixture is made
# from the open-licensed bin/emoji-fallback.ttf (it carries Latin text glyphs too), so no font is committed.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Bin = Join-Path $RepoRoot 'Shared/CIPPSharp/bin'
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Core.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Pdf.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'CIPPSharp.dll'))
    $script:Good = [System.IO.File]::ReadAllBytes((Join-Path $Bin 'emoji-fallback.ttf'))

    function Get-PatchedFont {
        # A copy of the good font with $Bytes written at $Offset inside $Table (the file start when no table is named).
        param([string]$Table, [int]$Offset, [byte[]]$Bytes)
        $Font = [byte[]]$script:Good.Clone()
        $Start = 0
        if ($Table) {
            $Count = $Font[4] * 256 + $Font[5]
            for ($i = 0; $i -lt $Count; $i++) {
                $Record = 12 + 16 * $i
                if ([System.Text.Encoding]::ASCII.GetString($Font, $Record, 4) -eq $Table) {
                    $Start = (($Font[$Record + 8] * 256 + $Font[$Record + 9]) * 256 + $Font[$Record + 10]) * 256 + $Font[$Record + 11]
                }
            }
        }
        [System.Array]::Copy($Bytes, 0, $Font, $Start + $Offset, $Bytes.Length)
        return , $Font
    }
}

Describe 'ReportFonts.Validate' {
    It 'accepts a static TrueType font' {
        [CIPP.Reporting.ReportFonts]::Validate($script:Good) | Should -BeNullOrEmpty
    }
    It 'refuses a font collection' {
        [CIPP.Reporting.ReportFonts]::Validate((Get-PatchedFont -Bytes ([System.Text.Encoding]::ASCII.GetBytes('ttcf')))) | Should -BeLike '*collections*'
    }
    It 'refuses a WOFF file' {
        [CIPP.Reporting.ReportFonts]::Validate((Get-PatchedFont -Bytes ([System.Text.Encoding]::ASCII.GetBytes('wOFF')))) | Should -BeLike '*WOFF*'
    }
    It 'refuses a truncated file' {
        [CIPP.Reporting.ReportFonts]::Validate([byte[]]$script:Good[0..([int]($script:Good.Length / 3))]) | Should -BeLike '*incomplete*'
    }
    It 'refuses a file that is not a font' {
        [CIPP.Reporting.ReportFonts]::Validate([System.Text.Encoding]::ASCII.GetBytes('This is a text file, not a font. ' * 20)) | Should -BeLike '*not a TrueType or OpenType font*'
    }
    It 'refuses an empty file' {
        [CIPP.Reporting.ReportFonts]::Validate([byte[]]::new(0)) | Should -BeLike '*empty*'
        [CIPP.Reporting.ReportFonts]::Validate($null) | Should -BeLike '*empty*'
    }
    It 'refuses a font whose fsType is <Name>' -ForEach @(
        @{ Name = 'restricted'; Bits = [byte[]](0x00, 0x02); Reason = '*embedded*' }
        @{ Name = 'no subsetting'; Bits = [byte[]](0x01, 0x00); Reason = '*subsetted*' }
        @{ Name = 'bitmap only'; Bits = [byte[]](0x02, 0x00); Reason = '*bitmap*' }
    ) {
        [CIPP.Reporting.ReportFonts]::Validate((Get-PatchedFont -Table 'OS/2' -Offset 8 -Bytes $Bits)) | Should -BeLike $Reason
    }
}

Describe 'ReportFonts.Register' {
    It 'registers a family from its regular face alone' {
        [CIPP.Reporting.ReportFonts]::IsRegistered('registry-test:1') | Should -BeFalse
        [CIPP.Reporting.ReportFonts]::Register('registry-test:1', $script:Good, $null, $null, $null)
        [CIPP.Reporting.ReportFonts]::IsRegistered('registry-test:1') | Should -BeTrue
    }
    It 'throws the reason for a face it cannot use and registers nothing' {
        $Restricted = Get-PatchedFont -Table 'OS/2' -Offset 8 -Bytes ([byte[]](0x00, 0x02))
        { [CIPP.Reporting.ReportFonts]::Register('registry-test:2', $script:Good, $Restricted, $null, $null) } | Should -Throw '*Bold font:*embedded*'
        [CIPP.Reporting.ReportFonts]::IsRegistered('registry-test:2') | Should -BeFalse
    }
    It 'drops the oldest family once the registry is full' {
        foreach ($i in 1..17) { [CIPP.Reporting.ReportFonts]::Register("registry-bound:$i", $script:Good, $null, $null, $null) }
        [CIPP.Reporting.ReportFonts]::IsRegistered('registry-bound:1') | Should -BeFalse
        [CIPP.Reporting.ReportFonts]::IsRegistered('registry-bound:17') | Should -BeTrue
    }
}
