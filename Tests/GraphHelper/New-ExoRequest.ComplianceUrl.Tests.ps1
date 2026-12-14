BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-AuthorisedRequest { param($TenantID) $true }
    function Get-GraphToken { param($Tenantid, $scope, [switch]$AsApp, [switch]$UseCertificate) @{ Authorization = 'Bearer t' } }
    function Get-Tenants { param([switch]$IncludeErrors, $TenantFilter) [pscustomobject]@{ customerId = 'tid'; defaultDomainName = 'contoso.example'; initialDomainName = 'contoso.onmicrosoft.com' } }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-CIPPTable { param($tablename) @{ TableName = $tablename } }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) $script:Stored = $Entity.ComplianceUrl }
    function Write-Information { param($MessageData) }
    function Invoke-CIPPRestMethod {
        param($Uri, $Method, $Body, $Headers, $ContentType, $ResponseHeadersVariable, $MaximumRedirection, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $TimeoutSec)
        if ($null -ne $MaximumRedirection) {
            Set-Variable -Name $ResponseHeadersVariable -Scope 1 -Value @{ Location = $script:Location }
            return
        }
        $script:Posted = $Uri
        [pscustomobject]@{ value = @([pscustomobject]@{ Name = 'Credit Card Number' }) }
    }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GraphHelper/New-ExoRequest.ps1')
}

Describe 'New-ExoRequest compliance URL' {
    BeforeEach {
        $script:Stored = $null
        $script:Posted = $null
    }

    It 'uses the compliance endpoint itself when the lookup is not redirected' {
        $script:Location = $null
        $Result = New-ExoRequest -tenantid 'contoso.example' -cmdlet 'Get-DlpSensitiveInformationType' -Compliance
        $Result.Name | Should -Be 'Credit Card Number'
        $Posted | Should -Be 'https://ps.compliance.protection.outlook.com/adminapi/beta/tid/InvokeCommand'
        $Stored | Should -BeNullOrEmpty
    }

    It 'uses and stores the regional endpoint when the lookup is redirected' {
        $script:Location = 'https://nam12b.ps.compliance.protection.outlook.com/adminapi/beta/tid/EXOBanner'
        $Result = New-ExoRequest -tenantid 'contoso.example' -cmdlet 'Get-DlpSensitiveInformationType' -Compliance
        $Result.Name | Should -Be 'Credit Card Number'
        $Posted | Should -Be 'https://nam12b.ps.compliance.protection.outlook.com/adminapi/beta/tid/InvokeCommand'
        $Stored | Should -Be 'https://nam12b.ps.compliance.protection.outlook.com'
    }
}
