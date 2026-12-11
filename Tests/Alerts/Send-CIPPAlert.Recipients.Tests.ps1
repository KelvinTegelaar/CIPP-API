BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CIPPTable { param([string]$TableName) }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter, $Property, $First) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, $Tenant, [switch]$EscapeForJson) }
    function New-GraphPostRequest { param($uri, $tenantid, $NoAuthCheck, $type, $body) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData, $headers) }
    function Get-CippException { param($Exception) }

    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Send-CIPPAlert.ps1')
}

Describe 'Send-CIPPAlert - email recipients' {
    BeforeEach {
        $script:SentBody = $null
        $script:ConfigEmail = 'alerts@contoso.com'
        Mock -CommandName Get-CIPPTable -MockWith { @{} }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { @{ email = $script:ConfigEmail } }
        Mock -CommandName Get-CIPPTextReplacement -MockWith { param($TenantFilter, $Text) $Text }
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName New-GraphPostRequest -MockWith { param($uri, $tenantid, $NoAuthCheck, $type, $body) $script:SentBody = $body }
    }

    It 'sends to <Expected> for the custom address <AltEmail> and the configured address <ConfigEmail>' -ForEach @(
        @{ AltEmail = 'one@fabrikam.com, two@fabrikam.com'; ConfigEmail = 'alerts@contoso.com'; Expected = 'one@fabrikam.com', 'two@fabrikam.com' }
        @{ AltEmail = 'one@fabrikam.com;two@fabrikam.com'; ConfigEmail = 'alerts@contoso.com'; Expected = 'one@fabrikam.com', 'two@fabrikam.com' }
        @{ AltEmail = 'one@fabrikam.com'; ConfigEmail = 'alerts@contoso.com'; Expected = , 'one@fabrikam.com' }
        @{ AltEmail = $null; ConfigEmail = 'alerts@contoso.com'; Expected = , 'alerts@contoso.com' }
        @{ AltEmail = $null; ConfigEmail = 'alerts@contoso.com, second@contoso.com'; Expected = 'alerts@contoso.com', 'second@contoso.com' }
    ) {
        $script:ConfigEmail = $ConfigEmail

        $null = Send-CIPPAlert -Type 'email' -Title 'Alert' -HTMLContent '<p>body</p>' -TenantFilter 'contoso.onmicrosoft.com' -altEmail $AltEmail

        @(foreach ($Recipient in ($script:SentBody | ConvertFrom-Json).message.toRecipients) { $Recipient.EmailAddress.Address }) | Should -Be $Expected
    }

    It 'passes a variable in a single custom address through untouched' {
        $null = Send-CIPPAlert -Type 'email' -Title 'Alert' -HTMLContent '<p>body</p>' -TenantFilter 'contoso.onmicrosoft.com' -altEmail 'mail+%initialdomainprefix%@fabrikam.com'

        ($script:SentBody | ConvertFrom-Json).message.toRecipients.EmailAddress.Address | Should -Be 'mail+%initialdomainprefix%@fabrikam.com'
        Should -Invoke Get-CIPPTextReplacement -Times 0 -Exactly -ParameterFilter { $Text -like '*%initialdomainprefix%*' }
    }
}
