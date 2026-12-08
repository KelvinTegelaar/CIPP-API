# Pester tests for the headingFontId / bodyFontId fields of Invoke-ExecBrandingSettings (Set, SavePreset).
# Storage is in-memory. The font actions themselves are covered by Invoke-ExecReportFont.Tests.ps1.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Bin = Join-Path $RepoRoot 'Shared/CIPPSharp/bin'
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Core.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'OfficeIMO.Pdf.dll'))
    [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Bin 'CIPPSharp.dll'))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Reporting/Get-CippReportDateFormat.ps1')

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
    function Get-CIPPBrandingSettings { param([switch]$PersistMigration) [pscustomobject]@{ colour = '#F77F00' } }
    function Get-CIPPBrandingPreset { param($Id, [switch]$SkipImageData) @() }
    function ConvertTo-CIPPCoverImageIdList { param($Value) return , [string[]]@() }

    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecBrandingSettings.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function New-Request {
        param([hashtable]$Body)
        return [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ExecBrandingSettings' }
            Headers = @{}
            Query   = @{}
            Body    = [pscustomobject]$Body
        }
    }

    $script:FontId = '11111111-1111-1111-1111-111111111111'
}

Describe 'Invoke-ExecBrandingSettings font fields' {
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

    It '<Action> refuses a font id that does not exist' -ForEach @(
        @{ Action = 'Set'; Extra = @{} }
        @{ Action = 'SavePreset'; Extra = @{ name = 'Preset' } }
    ) {
        $Response = Invoke-ExecBrandingSettings -Request (New-Request (@{ Action = $Action; colour = '#342858'; bodyFontId = '22222222-2222-2222-2222-222222222222' } + $Extra))

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*bodyFontId was not found*'
        $script:Saved | Should -BeNullOrEmpty
    }

    It 'Set stores a font id that exists and clears one sent empty' {
        $Response = Invoke-ExecBrandingSettings -Request (New-Request @{ Action = 'Set'; headingFontId = ''; bodyFontId = $script:FontId })

        $Response.StatusCode | Should -Be 200
        $script:Saved[0].headingFontId | Should -Be ''
        $script:Saved[0].bodyFontId | Should -Be $script:FontId
    }

    It 'no longer takes the font action <_>' -ForEach @('UploadFont', 'AddGoogleFont', 'DeleteFont') {
        $Response = Invoke-ExecBrandingSettings -Request (New-Request @{ Action = $_; family = 'Jost'; id = $script:FontId })

        $Response.StatusCode | Should -Be 400
        $script:Events | Should -BeNullOrEmpty
    }
}
