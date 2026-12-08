BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Reporting/ConvertTo-CippReportFileName.ps1')
}

Describe 'ConvertTo-CippReportFileName' {
    It 'replaces unsafe characters with underscores and appends the extension' {
        ConvertTo-CippReportFileName -Name 'Executive Report (contoso.onmicrosoft.com) / Q1' -Extension 'pdf' |
            Should -Be 'Executive_Report__contoso_onmicrosoft_com____Q1.pdf'
    }
}
