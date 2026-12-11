BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance) }
    function Get-NormalizedError { param($Message) "$Message" }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPDlpComplianceFieldList.ps1')

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-ListDlpCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-List {
        Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = [pscustomobject]@{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
    }

    $script:Fixture = Get-Content -LiteralPath (Join-Path $RepoRoot 'Tests/Fixtures/Dlp/list-policies.json') -Raw | ConvertFrom-Json
}

Describe 'Invoke-ListDlpCompliancePolicy' {
    BeforeEach {
        $script:Policies = $script:Fixture.Policies
        Mock New-ExoRequest {
            switch ($cmdlet) {
                'Get-DlpCompliancePolicy' { $script:Policies }
                'Get-DlpComplianceRule' { $script:Fixture.Rules }
            }
        }
    }

    It 'shows <Name> as applying to <Expected>' -ForEach @(
        @{ Name = 'Exchange only'; Expected = 'Exchange' }
        @{ Name = 'One site and OneDrive shared by one user'; Expected = 'SharePoint, OneDrive' }
        @{ Name = 'All sites except one'; Expected = 'SharePoint' }
        @{ Name = 'Teams users and a group'; Expected = 'Teams' }
        @{ Name = 'Devices for one user'; Expected = 'Devices' }
        @{ Name = 'Exchange senders in a group'; Expected = 'Exchange' }
        @{ Name = 'Default DLP policy - Protect sensitive M365 Copilot interactions'; Expected = 'Microsoft 365 Copilot' }
        @{ Name = 'Default policy for Teams'; Expected = 'Teams' }
        @{ Name = 'Default policy for devices'; Expected = 'Devices' }
        @{ Name = 'U.S. Financial Data'; Expected = 'Exchange, SharePoint, OneDrive' }
    ) {
        $Response = Invoke-List

        $Response.StatusCode | Should -Be 200
        $Row = @($Response.Body).Where({ $_.Name -eq $Name })[0]
        $Row.ScopedLocations | Should -Be $Expected
        $Row.Workload | Should -BeLike 'Exchange, SharePoint, OneDriveForBusiness*'
    }

    It 'keeps every row, its rules and its other properties' {
        $Rows = @((Invoke-List).Body)

        $Rows.Count | Should -Be 11
        $Teams = $Rows.Where({ $_.Name -eq 'Default policy for Teams' })[0]
        $Teams.RuleCount | Should -Be 4
        $Teams.TeamsLocation | Should -Be @('All')
        $Rows.Where({ $_.Name -eq 'Teams users and a group' })[0].TeamsLocationException | Should -Be @('User Four')
        Should -Invoke New-ExoRequest -Times 2 -Exactly
    }

    It 'shows <Field> as <Expected>' -ForEach @(
        @{ Field = 'OnPremisesScannerDlpLocation'; Expected = 'On-premises scanner' }
        @{ Field = 'ThirdPartyAppDlpLocation'; Expected = 'Third-party apps' }
        @{ Field = 'PowerBIDlpLocation'; Expected = 'Power BI' }
    ) {
        $Policy = $script:Fixture.Policies.Where({ $_.Name -eq 'Exchange only' })[0].PSObject.Copy()
        $Policy.ExchangeLocation = @()
        $Policy.$Field = @('All')
        $script:Policies = @($Policy)

        @((Invoke-List).Body)[0].ScopedLocations | Should -Be $Expected
    }

    It 'names an application by its display name, not its ID' {
        $Policy = $script:Fixture.Policies.Where({ $_.Name -eq 'Exchange only' })[0].PSObject.Copy()
        $Policy.ExchangeLocation = @()
        $Policy.Locations = '[{"Workload":"Applications","Location":"11111111-2222-3333-4444-555555555555","LocationDisplayName":"Contoso Chat","LocationSource":"Entra","LocationType":"Individual","Inclusions":[{"Type":"Tenant","Identity":"All"}]}]'
        $script:Policies = @($Policy)

        @((Invoke-List).Body)[0].ScopedLocations | Should -Be 'Contoso Chat'
    }

    It 'returns an empty list when the tenant has no DLP policies' {
        $script:Policies = $null

        $Response = Invoke-List

        $Response.StatusCode | Should -Be 200
        @($Response.Body | Where-Object { $_ }).Count | Should -Be 0
    }
}
