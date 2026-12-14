# Pester tests for how ConvertTo-CippReportPdf turns a branding's headingFontId / bodyFontId into a
# registered font: the family's files are read from storage once, and a family that cannot be read
# leaves the report in the built-in font instead of failing it.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Bin = Join-Path $RepoRoot 'Shared/CIPPSharp/bin'
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Core.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Pdf.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'CIPPSharp.dll'))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/ConvertTo-CippReportPdf.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Reporting/Format-CippReportDate.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Reporting/Get-CippReportDateFormat.ps1')

    $script:Font = [System.IO.File]::ReadAllBytes((Join-Path $Bin 'emoji-fallback.ttf'))
    function Get-CIPPTable { param($TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter) $script:Family }
    function New-CIPPAzStorageRequest {
        [CmdletBinding()]
        param($Service, $Resource, $Method = 'GET')
        $script:Downloads.Add($Resource)
        if ($script:FailDownload) { throw 'blob not found' }
        [pscustomobject]@{ Bytes = $script:Font; Length = $script:Font.Length }
    }
    function Write-LogMessage { param($API, $tenant, $message, $sev) $script:Warnings.Add($message) }

    $script:Blocks = @(@{ type = 'blank'; title = 'Summary'; content = '<h2>Heading</h2><p>Body text</p>' })
}

Describe 'ConvertTo-CippReportPdf font wiring' {
    BeforeEach {
        $script:Downloads = [System.Collections.Generic.List[string]]::new()
        $script:Warnings = [System.Collections.Generic.List[string]]::new()
        $script:FailDownload = $false
    }

    It 'still returns a PDF, in the built-in font, when the font files cannot be downloaded' {
        $Id = (New-Guid).Guid
        $script:Family = [pscustomobject]@{ RowKey = $Id; faces = 'regular'; version = 'v1' }
        $script:FailDownload = $true
        $Pdf = ConvertTo-CippReportPdf -Blocks $script:Blocks -TenantName 'Contoso' -ReportName 'Font Test' -Branding ([pscustomobject]@{ colour = '#0E4C92'; coverStock = 'none'; headingFontId = $Id; bodyFontId = $Id })

        [System.Text.Encoding]::ASCII.GetString($Pdf[0..4]) | Should -Be '%PDF-'
        [System.Text.Encoding]::Latin1.GetString($Pdf) | Should -Not -Match 'CippFont'
        $script:Warnings.Count | Should -Be 1
    }

    It 'still returns a PDF when the font family no longer exists' {
        $script:Family = $null
        $Pdf = ConvertTo-CippReportPdf -Blocks $script:Blocks -TenantName 'Contoso' -ReportName 'Font Test' -Branding @{ colour = '#0E4C92'; coverStock = 'none'; bodyFontId = (New-Guid).Guid }

        [System.Text.Encoding]::ASCII.GetString($Pdf[0..4]) | Should -Be '%PDF-'
        $script:Downloads | Should -BeNullOrEmpty
        $script:Warnings.Count | Should -Be 1
    }

    It 'embeds the family and reads its files only once per version' {
        $Id = (New-Guid).Guid
        $script:Family = [pscustomobject]@{ RowKey = $Id; faces = 'regular'; version = 'v1' }
        $Branding = '{"colour":"#0E4C92","coverStock":"none","headingFontId":"' + $Id + '","bodyFontId":""}'
        $Pdf = ConvertTo-CippReportPdf -Blocks $script:Blocks -TenantName 'Contoso' -ReportName 'Font Test' -Branding $Branding
        $null = ConvertTo-CippReportPdf -Blocks $script:Blocks -TenantName 'Contoso' -ReportName 'Font Test' -Branding $Branding

        [System.Text.Encoding]::Latin1.GetString($Pdf) | Should -Match 'CippFont'
        $script:Downloads | Should -Be @("report-fonts/$Id/regular")
        $script:Warnings | Should -BeNullOrEmpty
    }
}
