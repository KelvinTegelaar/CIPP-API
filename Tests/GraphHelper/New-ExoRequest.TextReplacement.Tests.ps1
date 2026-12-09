BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/GraphHelper/New-ExoRequest.ps1'

    function Get-AuthorisedRequest { param($TenantID) $true }
    function Get-GraphToken { param($Tenantid, $scope, [switch]$AsApp, [switch]$UseCertificate) @{ Authorization = 'Bearer t' } }
    function Get-Tenants { param([switch]$IncludeErrors, $TenantFilter) [pscustomobject]@{ customerId = 'tid'; defaultDomainName = 'contoso.example'; initialDomainName = 'contoso.onmicrosoft.com'; ComplianceUrl = 'https://compliance.example' } }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Invoke-CIPPRestMethod { param($Uri, $Method, $Body, $Headers, $ContentType, $ResponseHeadersVariable, $MaximumRedirection, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $TimeoutSec) }
    function Write-Information { param($MessageData) }

    . $FunctionPath
}

Describe 'New-ExoRequest text replacement' {
    BeforeEach {
        $script:Body = $null
        Mock Get-CIPPTextReplacement { $Text.Replace('%SiteAdmin%', 'admin@contoso.example') }
        Mock Invoke-CIPPRestMethod { $script:Body = $Body; @{ value = @() } }
    }

    It 'sends the body through the variable replacement' {
        $null = New-ExoRequest -tenantid 'contoso.example' -cmdlet 'Set-DlpComplianceRule' -cmdParams @{ NotifyEmailCustomText = 'Owner: %%SiteAdmin%%' }
        ($script:Body | ConvertFrom-Json).CmdletInput.Parameters.NotifyEmailCustomText | Should -BeExactly 'Owner: %admin@contoso.example%'
        Should -Invoke Get-CIPPTextReplacement -Times 1 -Exactly -ParameterFilter { $EscapeForJson -and $TenantFilter -eq 'contoso.example' }
    }

    It 'sends the body as serialised with -SkipTextReplacement' {
        $null = New-ExoRequest -tenantid 'contoso.example' -cmdlet 'Set-DlpComplianceRule' -cmdParams @{ NotifyEmailCustomText = 'Owner: %%SiteAdmin%%' } -Compliance -SkipTextReplacement
        $Sent = ($script:Body | ConvertFrom-Json).CmdletInput
        $Sent.CmdletName | Should -BeExactly 'Set-DlpComplianceRule'
        $Sent.Parameters.NotifyEmailCustomText | Should -BeExactly 'Owner: %%SiteAdmin%%'
        Should -Invoke Get-CIPPTextReplacement -Times 0 -Exactly
    }
}
