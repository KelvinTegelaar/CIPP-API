# Pester tests for uploaded heading and body fonts in the PDF renderer: with both set, only the page
# chrome (watermark, footer, page numbers) and code stay in the standard fonts; an unregistered key and
# a character the font lacks both still render. The fonts are bin/emoji-fallback.ttf, which is
# open-licensed and carries Latin text glyphs, registered under two keys.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Bin = Join-Path $RepoRoot 'Shared/CIPPSharp/bin'
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Core.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Pdf.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'CIPPSharp.dll'))
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'ConvertTo-CippReportPdf.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Reporting/Format-CippReportDate.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Reporting/Get-CippReportDateFormat.ps1')
    function Get-CIPPBrandingSettings { @{} }
    function Get-CIPPBrandingPreset { param($Id, [switch]$SkipImageData) @() }

    $script:Font = [System.IO.File]::ReadAllBytes((Join-Path $Bin 'emoji-fallback.ttf'))
    [CIPP.Reporting.ReportFonts]::Register('render-test-heading:1', $script:Font, $null, $null, $null)
    [CIPP.Reporting.ReportFonts]::Register('render-test-body:1', $script:Font, $null, $null, $null)

    $script:Branding = @{ colour = '#0E4C92'; coverStock = 'none'; watermarkEnabled = $true; watermarkText = 'FONTMARK'; footerText = 'Font footer' }
    # One of everything that draws text: cover, page header, section titles, headings, paragraphs with
    # marks, lists, a callout, stat cards, a chart, a table and a code block.
    $script:Blocks = @(
        @{ type = 'blank'; title = 'Summary'; content = '<h2>Heading</h2><p>Body <strong>bold</strong> <em>italic</em> <code>inline</code></p><ul><li>one</li></ul><ol><li>two</li></ol>' }
        @{ type = 'infobox'; title = 'Callout'; content = "First line`n`n- bullet" }
        @{ type = 'alertbox'; title = 'Alert'; content = 'Alert body' }
        @{ type = 'scorecard'; title = 'Stats'; stats = @(@{ value = '3'; label = 'Anonymous'; caption = 'caption' }, @{ value = '7'; label = 'No expiry' }) }
        @{ type = 'chart'; title = 'Chart'; chartKind = 'donut'; chartData = @(@{ label = 'High'; value = 5 }, @{ label = 'Low'; value = 9 }) }
        @{ type = 'richtable'; title = 'Table'; columns = @(@{ header = 'Name'; key = 'n'; bold = $true }, @{ header = 'State'; key = 's'; toneField = 't' }); rows = @(@{ n = 'MFA'; s = 'Review'; t = 'fail' }) }
        @{ type = 'richbullets'; items = @(@{ label = 'Label'; text = 'text' }) }
        @{ type = 'progress'; items = @(@{ label = 'Coverage'; value = 40 }) }
        @{ type = 'database'; title = 'Raw'; format = 'json'; content = 'CODETEXT' }
    )

    function Get-StandardFontText {
        # Every string the PDF draws in a standard (not embedded) font. Content streams are uncompressed;
        # OfficeIMO names an embedded font's resource FN<hash> and a standard one F<n> or FW.
        param([byte[]]$Pdf)
        $Found = [System.Collections.Generic.List[string]]::new()
        $Resource = ''
        foreach ($Line in [System.Text.Encoding]::Latin1.GetString($Pdf).Split("`n")) {
            if ($Line -match '^/(\S+) [\d.]+ Tf$') { $Resource = $Matches[1]; continue }
            if ($Resource -like 'FN*' -or $Line -notmatch 'T[jJ]$') { continue }
            $Shown = [System.Text.StringBuilder]::new()
            foreach ($Hex in [regex]::Matches($Line, '<([0-9A-Fa-f]+)>')) {
                [void]$Shown.Append([System.Text.Encoding]::Latin1.GetString([System.Convert]::FromHexString($Hex.Groups[1].Value)))
            }
            $Found.Add($Shown.ToString().Trim())
        }
        return $Found
    }
}

Describe 'ConvertTo-CippReportPdf with uploaded fonts' {
    It 'draws everything but the watermark and code in the heading and body fonts' {
        $Pdf = ConvertTo-CippReportPdf -Blocks $script:Blocks -TenantName 'Contoso' -ReportName 'Font Test' -Branding ($script:Branding + @{ headingFont = 'render-test-heading:1'; bodyFont = 'render-test-body:1' })
        $Families = [regex]::Matches([System.Text.Encoding]::Latin1.GetString($Pdf), '/BaseFont /(?:[A-Z]{6}\+)?(CippFont\d+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        @($Families).Count | Should -Be 2
        $Standard = @(Get-StandardFontText -Pdf $Pdf)
        $Standard | Should -Contain 'FONTMARK'
        $Standard | Should -Not -Contain 'Font footer'
        $Standard | Should -Contain 'CODETEXT'
        $Standard | Where-Object { $_ -notmatch '^(FONTMARK|CODETEXT|inline|\s*)$' } | Should -BeNullOrEmpty
    }

    It 'draws the same report in the standard fonts when no font is set' {
        $Pdf = ConvertTo-CippReportPdf -Blocks $script:Blocks -TenantName 'Contoso' -ReportName 'Font Test' -Branding $script:Branding
        [System.Text.Encoding]::Latin1.GetString($Pdf) | Should -Not -Match 'CippFont'
        @(Get-StandardFontText -Pdf $Pdf) | Should -Contain 'Heading'
    }

    It 'renders in the standard fonts when a font key is not registered' {
        [CIPP.Reporting.ReportFonts]::IsRegistered('render-test-missing:1') | Should -BeFalse
        $Pdf = ConvertTo-CippReportPdf -Blocks $script:Blocks -TenantName 'Contoso' -ReportName 'Font Test' -Branding ($script:Branding + @{ headingFont = 'render-test-missing:1'; bodyFont = 'render-test-missing:1' })
        [System.Text.Encoding]::ASCII.GetString($Pdf[0..4]) | Should -Be '%PDF-'
        [System.Text.Encoding]::Latin1.GetString($Pdf) | Should -Not -Match 'CippFont'
    }

    It 'renders a character the uploaded font has no glyph for' {
        # The font with U+0192 taken out of both cmap subtables (its one-character segment and group are
        # moved to the unused U+0191), so the florin sign has no glyph.
        $Gapped = [byte[]]$script:Font.Clone()
        $Read = { param($At, $Size) $Value = 0; for ($k = 0; $k -lt $Size; $k++) { $Value = $Value * 256 + $Gapped[$At + $k] }; $Value }
        $Cmap = 0
        for ($i = 0; $i -lt (& $Read 4 2); $i++) {
            if ([System.Text.Encoding]::ASCII.GetString($Gapped, 12 + 16 * $i, 4) -eq 'cmap') { $Cmap = & $Read (12 + 16 * $i + 8) 4 }
        }
        for ($i = 0; $i -lt (& $Read ($Cmap + 2) 2); $i++) {
            $Sub = $Cmap + (& $Read ($Cmap + 4 + 8 * $i + 4) 4)
            $Format = & $Read $Sub 2
            # Format 4: endCode[] then startCode[] as 16-bit; format 12: (start, end, glyph) groups as 32-bit.
            $Scan = if ($Format -eq 4) { @{ From = $Sub + 14; To = $Sub + 16 + 2 * (& $Read ($Sub + 6) 2); Size = 2 } } else { @{ From = $Sub + 16; To = $Sub + 16 + 12 * (& $Read ($Sub + 12) 4); Size = 4 } }
            for ($At = $Scan.From; $At -lt $Scan.To; $At += $Scan.Size) {
                if ((& $Read $At $Scan.Size) -eq 0x192 -and ($Format -eq 4 -or ($At - $Scan.From) % 12 -ne 8)) { $Gapped[$At + $Scan.Size - 1] = 0x91 }
            }
        }
        [CIPP.Reporting.ReportFonts]::Validate($Gapped) | Should -BeNullOrEmpty
        [CIPP.Reporting.ReportFonts]::Register('render-test-gapped:1', $Gapped, $null, $null, $null)
        $Florin = [string][char]0x192
        $Blocks = @(
            @{ type = 'blank'; title = "Title $Florin"; content = "<p>Paragraph $Florin</p>" }
            @{ type = 'scorecard'; stats = @(@{ value = "$Florin 3"; label = "Label $Florin" }) }
            @{ type = 'chart'; title = "Chart $Florin"; chartData = @(@{ label = "High $Florin"; value = 5 }) }
        )
        $Pdf = ConvertTo-CippReportPdf -Blocks $Blocks -TenantName "Contoso $Florin" -ReportName "Font $Florin" -Branding ($script:Branding + @{ headingFont = 'render-test-gapped:1'; bodyFont = 'render-test-gapped:1' })
        [System.Text.Encoding]::ASCII.GetString($Pdf[0..4]) | Should -Be '%PDF-'
        [System.Text.Encoding]::Latin1.GetString($Pdf) | Should -Match 'CippFont'
    }
}
