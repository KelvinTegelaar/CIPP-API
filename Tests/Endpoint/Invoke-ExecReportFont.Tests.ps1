# Pester tests for Invoke-ExecReportFont (UploadFont from files or a zip, AddGoogleFont, DeleteFont).
# Storage is in-memory and web calls are mocked; the font is the open-licensed
# bin/emoji-fallback.ttf.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Bin = Join-Path $RepoRoot 'Shared/CIPPSharp/bin'
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Core.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Pdf.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'CIPPSharp.dll'))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    # Every storage call lands in $script:Events in order, as '<what> <where>'.
    function Get-CIPPTable { param($TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity {
        param($Context, $Filter)
        $Rows = if ($Context -eq 'ReportFonts') { $script:FontRows } else { $script:ConfigRows }
        if ($Filter -match "RowKey eq '([^']+)'") { return $Rows | Where-Object { $_.RowKey -eq $Matches[1] } }
        return $Rows
    }
    function Add-CIPPAzDataTableEntity {
        param($Context, $Entity, [switch]$Force)
        if ($script:FailRowWrite -and $Context -eq 'ReportFonts') { throw 'table write failed' }
        $script:Events.Add("row $Context")
        $script:Saved.Add($Entity)
    }
    function Remove-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) $script:Events.Add("remove $Context $($Entity.RowKey)") }
    function New-CIPPAzStorageRequest {
        [CmdletBinding()]
        param($Service, $Resource, $Component, $QueryParams, $Method = 'GET', $Body, $ContentType)
        if ($Component -eq 'list') { return [pscustomobject]@{ Name = 'report-fonts' } }
        $script:Events.Add("$Method $($Resource -replace '/[0-9a-f-]{36}/', '/<id>/')")
    }
    function Write-LogMessage { param($API, $tenant, $headers, $message, $Sev) }

    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecReportFont.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function New-Request {
        param([hashtable]$Body)
        return [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ExecReportFont' }
            Headers = @{}
            Query   = @{}
            Body    = [pscustomobject]$Body
        }
    }

    $script:Font = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes((Join-Path $Bin 'emoji-fallback.ttf')))
    $script:NotAFont = [System.Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes('This is a text file, not a font. ' * 20))
    $script:FontId = '11111111-1111-1111-1111-111111111111'

    function New-ZipBase64 {
        param([System.Collections.IDictionary]$Files)
        $Stream = [System.IO.MemoryStream]::new()
        $Zip = [System.IO.Compression.ZipArchive]::new($Stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        foreach ($Path in $Files.Keys) {
            $Writer = $Zip.CreateEntry($Path).Open()
            $Bytes = [System.Convert]::FromBase64String($Files[$Path])
            $Writer.Write($Bytes, 0, $Bytes.Length)
            $Writer.Dispose()
        }
        $Zip.Dispose()
        return [System.Convert]::ToBase64String($Stream.ToArray())
    }

    $script:GoogleCss = @'
@font-face {
  font-family: 'Test Sans';
  font-style: italic;
  font-weight: 400;
  src: url(https://fonts.gstatic.com/s/testsans/v1/italic.ttf) format('truetype');
}
@font-face {
  font-family: 'Test Sans';
  font-style: normal;
  font-weight: 400;
  src: url(https://fonts.gstatic.com/s/testsans/v1/regular.ttf) format('truetype');
}
@font-face {
  font-family: 'Test Sans';
  font-style: normal;
  font-weight: 700;
  src: url(https://fonts.gstatic.com/s/testsans/v1/bold.ttf) format('truetype');
}
'@
}

Describe 'Invoke-ExecReportFont' {
    BeforeEach {
        $script:Events = [System.Collections.Generic.List[string]]::new()
        $script:Saved = [System.Collections.Generic.List[object]]::new()
        $script:FailRowWrite = $false
        $script:FontRows = @([pscustomobject]@{ PartitionKey = 'ReportFont'; RowKey = $script:FontId; name = 'Brand Sans'; faces = 'regular,bold'; totalBytes = 10; version = 'v1' })
        $script:ConfigRows = @(
            [pscustomobject]@{ PartitionKey = 'BrandingSettings'; RowKey = 'BrandingSettings'; colour = '#F77F00'; headingFontId = $script:FontId; bodyFontId = '' }
            [pscustomobject]@{ PartitionKey = 'BrandingPresets'; RowKey = 'preset-1'; name = 'Client'; headingFontId = ''; bodyFontId = $script:FontId }
            [pscustomobject]@{ PartitionKey = 'BrandingPresets'; RowKey = 'preset-2'; name = 'Plain'; headingFontId = ''; bodyFontId = '' }
        )
    }

    It 'refuses a family with an invalid face and stores nothing' {
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'UploadFont'; name = 'New Font'; regular = $script:Font; bold = $script:NotAFont })

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*bold font file*not a TrueType or OpenType font*'
        $script:Events | Should -BeNullOrEmpty
    }

    It 'refuses a duplicate name whatever its case' {
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'UploadFont'; name = 'brand sans'; regular = $script:Font })

        $Response.StatusCode | Should -Be 400
        $script:Events | Should -BeNullOrEmpty
    }

    It 'stores the files of a valid family before its row' {
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'UploadFont'; name = 'New Font'; regular = "data:font/ttf;base64,$($script:Font)"; bold = $script:Font })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -Be "Successfully added font family 'New Font'"
        $script:Events | Should -Be @('PUT report-fonts/<id>/regular', 'PUT report-fonts/<id>/bold', 'row ReportFonts')
        $script:Saved[0].name | Should -Be 'New Font'
        $script:Saved[0].faces | Should -Be 'regular,bold'
        $script:Saved[0].version | Should -Not -BeNullOrEmpty
    }

    It 'removes the stored files when the row cannot be written' {
        $script:FailRowWrite = $true
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'UploadFont'; name = 'New Font'; regular = $script:Font })

        $Response.StatusCode | Should -Be 500
        $script:Events | Should -Be @('PUT report-fonts/<id>/regular', 'DELETE report-fonts/<id>/regular')
    }

    It 'takes the static faces from a zip and names the family after the regular file' {
        $Zip = New-ZipBase64 ([ordered]@{
                'Test[wght].ttf'               = $script:NotAFont
                'Test-Regular.ttf'             = $script:NotAFont
                'static/Test_Wide-Regular.ttf' = $script:NotAFont
                'static/Test-Regular.ttf'      = $script:Font
                'static/Test-BoldItalic.ttf'   = $script:Font
            })
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'UploadFont'; zip = $Zip })

        $Response.StatusCode | Should -Be 200
        $script:Events | Should -Be @('PUT report-fonts/<id>/regular', 'PUT report-fonts/<id>/boldItalic', 'row ReportFonts')
        $script:Saved[0].name | Should -Be 'Test'
        $script:Saved[0].source | Should -Be 'Upload'
    }

    It 'refuses a zip with no regular static font file' {
        $Zip = New-ZipBase64 ([ordered]@{ 'Test[wght].ttf' = $script:Font; 'Test-Italic[wght].ttf' = $script:Font; 'static/Test-Bold.ttf' = $script:Font })
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'UploadFont'; name = 'Test'; zip = $Zip })

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*no regular static font file*variable font*'
        $script:Events | Should -BeNullOrEmpty
    }

    It 'adds a Google Fonts family from the faces Google offers' {
        # Pester tries the mock defined last first.
        Mock Invoke-WebRequest -ParameterFilter { $Uri -like 'https://fonts.googleapis.com/*' } -MockWith { [pscustomobject]@{ StatusCode = 200; Content = $script:GoogleCss } }
        Mock Invoke-WebRequest -ParameterFilter { $Uri -like 'https://fonts.googleapis.com/*:ital,wght@*' } -MockWith { [pscustomobject]@{ StatusCode = 400; Content = 'not available' } }
        Mock Invoke-WebRequest -ParameterFilter { $Uri -like 'https://fonts.gstatic.com/*' } -MockWith { [pscustomobject]@{ StatusCode = 200; Content = [System.Convert]::FromBase64String($script:Font) } }

        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'AddGoogleFont'; family = 'Test Sans' })

        $Response.StatusCode | Should -Be 200
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq 'https://fonts.googleapis.com/css2?family=Test+Sans:wght@400;700' -and $UserAgent -eq 'CIPP' }
        $script:Events | Should -Be @('PUT report-fonts/<id>/regular', 'PUT report-fonts/<id>/bold', 'PUT report-fonts/<id>/italic', 'row ReportFonts')
        $script:Saved[0].name | Should -Be 'Test Sans'
        $script:Saved[0].source | Should -Be 'Google Fonts'
    }

    It 'refuses a Google Fonts answer that points anywhere but fonts.gstatic.com' {
        $script:UntrustedCss = $script:GoogleCss.Replace('https://fonts.gstatic.com/s/testsans/v1/bold.ttf', 'https://fonts.gstatic.com.example.net/bold.ttf')
        Mock Invoke-WebRequest -MockWith { [pscustomobject]@{ StatusCode = 200; Content = $script:UntrustedCss } }

        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'AddGoogleFont'; family = 'Test Sans' })

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*does not trust*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        $script:Events | Should -BeNullOrEmpty
    }

    It 'answers 404 for a family Google Fonts does not have' {
        Mock Invoke-WebRequest -MockWith { [pscustomobject]@{ StatusCode = 400; Content = 'Font family not found' } }

        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'AddGoogleFont'; family = 'Nonsense Zzz' })

        $Response.StatusCode | Should -Be 404
        $Response.Body.Results | Should -BeLike '*not found on Google Fonts*'
        Should -Invoke Invoke-WebRequest -Times 3 -Exactly
        $script:Events | Should -BeNullOrEmpty
    }

    It 'AddGoogleFont requires a family' {
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'AddGoogleFont' })

        $Response.StatusCode | Should -Be 400
    }

    It 'says so when Google Fonts cannot be reached' {
        Mock Invoke-WebRequest -MockWith { throw 'No such host is known.' }

        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'AddGoogleFont'; family = 'Test Sans' })

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*could not reach Google Fonts*'
    }

    It 'deletes a family and clears it from the branding that used it' {
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'DeleteFont'; id = $script:FontId })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -BeLike "*the default branding, the 'Client' preset*built-in Helvetica*"
        $script:Saved.Count | Should -Be 2
        $script:Saved[0].headingFontId | Should -Be ''
        $script:Saved[1].bodyFontId | Should -Be ''
        $script:Events | Should -Contain 'DELETE report-fonts/<id>/regular'
        $script:Events | Should -Contain 'DELETE report-fonts/<id>/bold'
        $script:Events | Should -Contain "remove ReportFonts $($script:FontId)"
    }

    It 'refuses an action it does not know' {
        $Response = Invoke-ExecReportFont -Request (New-Request @{ Action = 'Set'; colour = '#342858' })

        $Response.StatusCode | Should -Be 400
        $script:Events | Should -BeNullOrEmpty
    }
}
