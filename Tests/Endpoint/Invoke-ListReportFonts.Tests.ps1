# Pester tests for the three modes of Invoke-ListReportFonts: the library list, one face's file and the Google
# Fonts catalogue. Storage is in-memory and the call to Google is mocked.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll'))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [string]$ContentType
        [object]$Headers
    }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function Write-LogMessage { param($API, $tenant, $headers, $message, $Sev) }
    function Get-CIPPTable { param($TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity {
        param($Context, $Filter)
        if ($Context -eq 'cacheGoogleFonts') { return $script:CacheRow }
        if ($Filter -match "RowKey eq '([^']+)'") { return $script:FontRows | Where-Object { $_.RowKey -eq $Matches[1] } }
        return $script:FontRows
    }
    function Add-CIPPAzDataTableEntity {
        param($Context, $Entity, [switch]$Force)
        if ($script:WriteFails) { throw 'The table is not available.' }
        $script:Written = @{ Table = $Context; Entity = $Entity; Force = [bool]$Force }
    }
    function New-CIPPAzStorageRequest {
        [CmdletBinding()]
        param($Service, $Resource)
        $script:Fetched = $Resource
        [pscustomobject]@{ Length = 5; Bytes = [byte[]](0x4F, 0x54, 0x54, 0x4F, 0x00) }
    }

    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListReportFonts.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function New-Request {
        param([hashtable]$Query = @{})
        return [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListReportFonts' }; Headers = @{}; Query = [pscustomobject]$Query }
    }
    $script:FontId = '11111111-1111-1111-1111-111111111111'
    $script:FontRows = @([pscustomobject]@{ PartitionKey = 'ReportFont'; RowKey = $script:FontId; name = 'Brand Sans'; faces = 'regular,bold'; totalBytes = 10; version = 'v1'; source = 'Google Fonts' })
    $script:Catalogue = @'
{
  "axisRegistry": [ { "tag": "wght" } ],
  "familyMetadataList": [
    { "family": "Second Sans", "category": "Sans Serif", "popularity": 2, "size": 1234, "designers": [ "Someone" ],
      "fonts": { "400": { "thickness": 4 }, "700": { "thickness": 7 } } },
    { "family": "Light Only", "category": "Display", "popularity": 1, "fonts": { "300": { "thickness": 3 } } },
    { "family": "Third Serif", "category": "Serif", "popularity": 30, "fonts": { "400": {} } },
    { "family": "First Serif", "category": "Serif", "popularity": 1,
      "fonts": { "100": {}, "400": {}, "400i": {}, "700": {}, "700i": {}, "900": {} } }
  ]
}
'@
}

Describe 'Invoke-ListReportFonts Google Fonts catalogue' {
    BeforeEach {
        $script:CacheRow = $null
        $script:Written = $null
        $script:WriteFails = $false
        $script:SavedData = '[{"family":"Saved Sans","category":"Sans Serif","styles":["regular"]},{"family":"Saved Serif","category":"Serif","styles":["regular","bold"]}]'
    }

    It 'serves the saved list without calling Google while it is under a day old' {
        Mock Invoke-WebRequest -MockWith { throw 'must not be called' }
        $script:CacheRow = [pscustomobject]@{ PartitionKey = 'GoogleFonts'; RowKey = 'Catalogue'; Data = $script:SavedData; Timestamp = [datetimeoffset]::UtcNow.AddHours(-23) }

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.family | Should -Be @('Saved Sans', 'Saved Serif')
        , $Response.Body.Results[0].styles | Should -BeOfType [array]
        $script:Written | Should -BeNullOrEmpty
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'fetches from Google and saves the list when <Name>' -ForEach @(
        @{ Name = 'nothing is saved'; AgeHours = $null }
        @{ Name = 'the saved list is over a day old'; AgeHours = 25 }
    ) {
        Mock Invoke-WebRequest -MockWith { [pscustomobject]@{ StatusCode = 200; Content = $script:Catalogue } }
        if ($AgeHours) {
            $script:CacheRow = [pscustomobject]@{ PartitionKey = 'GoogleFonts'; RowKey = 'Catalogue'; Data = $script:SavedData; Timestamp = [datetimeoffset]::UtcNow.AddHours(-$AgeHours) }
        }

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.Body.Results.family | Should -Be @('First Serif', 'Second Sans', 'Third Serif')
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        $script:Written.Table | Should -Be 'cacheGoogleFonts'
        $script:Written.Force | Should -BeTrue
        $script:Written.Entity.PartitionKey | Should -Be 'GoogleFonts'
        $script:Written.Entity.RowKey | Should -Be 'Catalogue'
        $Saved = $script:Written.Entity.Data | ConvertFrom-Json
        $Saved.family | Should -Be @('First Serif', 'Second Sans', 'Third Serif')
        , $Saved[2].styles | Should -BeOfType [array]
        $Saved[2].styles | Should -Be @('regular')
    }

    It 'serves an old saved list when Google Fonts cannot be reached' {
        Mock Invoke-WebRequest -MockWith { throw 'No such host is known.' }
        $script:CacheRow = [pscustomobject]@{ PartitionKey = 'GoogleFonts'; RowKey = 'Catalogue'; Data = $script:SavedData; Timestamp = [datetimeoffset]::UtcNow.AddHours(-30) }

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.family | Should -Be @('Saved Sans', 'Saved Serif')
        $script:Written | Should -BeNullOrEmpty
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'still returns the list when it cannot be saved' {
        Mock Invoke-WebRequest -MockWith { [pscustomobject]@{ StatusCode = 200; Content = $script:Catalogue } }
        $script:WriteFails = $true

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.family | Should -Be @('First Serif', 'Second Sans', 'Third Serif')
    }

    It 'returns slim rows, most popular first, without families that have no regular style' {
        Mock Invoke-WebRequest -MockWith { [pscustomobject]@{ StatusCode = 200; Content = $script:Catalogue } }

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.family | Should -Be @('First Serif', 'Second Sans', 'Third Serif')
        $Response.Body.Results[1].category | Should -Be 'Sans Serif'
        $Response.Body.Results[0].PSObject.Properties.Name | Should -Be @('family', 'category', 'styles')
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { "$Uri" -eq 'https://fonts.google.com/metadata/fonts' -and $UserAgent -eq 'CIPP' }
    }

    It 'lists which of the four styles each family has' {
        Mock Invoke-WebRequest -MockWith { [pscustomobject]@{ StatusCode = 200; Content = $script:Catalogue } }

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.Body.Results[0].styles | Should -Be @('regular', 'bold', 'italic', 'boldItalic')
        $Response.Body.Results[1].styles | Should -Be @('regular', 'bold')
        , $Response.Body.Results[2].styles | Should -BeOfType [array]
        $Response.Body.Results[2].styles | Should -Be @('regular')
    }

    It 'reads a catalogue that starts with the anti-hijacking prefix' {
        Mock Invoke-WebRequest -MockWith { [pscustomobject]@{ StatusCode = 200; Content = ")]}'`n$($script:Catalogue)" } }

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.Count | Should -Be 3
    }

    It 'answers 500 when Google Fonts cannot be reached and nothing is saved' {
        Mock Invoke-WebRequest -MockWith { throw 'No such host is known.' }

        $Response = Invoke-ListReportFonts -Request (New-Request @{ catalog = 'google' })

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*could not reach Google Fonts*'
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a catalogue it does not know'; Query = @{ catalog = 'adobe' } }
        @{ Name = 'the catalogue combined with a font face'; Query = @{ catalog = 'google'; familyId = '11111111-1111-1111-1111-111111111111'; face = 'regular' } }
    ) {
        Mock Invoke-WebRequest -MockWith { throw 'must not be called' }

        $Response = Invoke-ListReportFonts -Request (New-Request $Query)

        $Response.StatusCode | Should -Be 400
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }
}

Describe 'Invoke-ListReportFonts library' {
    BeforeEach { $script:Fetched = $null }

    It 'lists a single family as a list, without its files' {
        Mock Invoke-WebRequest -MockWith { throw 'must not be called' }

        $Response = Invoke-ListReportFonts -Request (New-Request)

        $Response.StatusCode | Should -Be 200
        , $Response.Body.Results | Should -BeOfType [array]
        $Response.Body.Results[0].id | Should -Be $script:FontId
        $Response.Body.Results[0].faces | Should -Be @('regular', 'bold')
        $Response.Body.Results[0].source | Should -Be 'Google Fonts'
        $script:Fetched | Should -BeNullOrEmpty
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }

    It 'returns the file of one face of a family' {
        $Response = Invoke-ListReportFonts -Request (New-Request @{ familyId = $script:FontId; face = 'bold' })

        $Response.StatusCode | Should -Be 200
        $script:Fetched | Should -Be "report-fonts/$($script:FontId)/bold"
        $Response.ContentType | Should -Be 'font/otf'
        $Response.Body.Length | Should -Be 5
    }

    It 'answers 404 for a face the family does not have' {
        $Response = Invoke-ListReportFonts -Request (New-Request @{ familyId = $script:FontId; face = 'italic' })

        $Response.StatusCode | Should -Be 404
        $script:Fetched | Should -BeNullOrEmpty
    }
}
