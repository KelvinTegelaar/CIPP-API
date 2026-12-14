BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Test-CippAccess { param($Request, [switch]$TenantList) @('AllTenants') }
    function Set-CIPPDlpCompliancePolicy { param($TenantFilter, $Template, $APIName, $Headers) }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippBulkStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPDlpTemplateRequirement.ps1')

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-AddDlpCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Deploy {
        param([string[]]$Tenants, [string]$Json = '{"Name":"Finance DLP","ExchangeLocation":"All"}')
        Invoke-AddDlpCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddDlpCompliancePolicy' }
                Headers = @{}
                Body    = [pscustomobject]@{
                    PowerShellCommand = $Json
                    selectedTenants   = @(foreach ($Tenant in $Tenants) { [pscustomobject]@{ value = $Tenant } })
                }
            }) -TriggerMetadata $null
    }
}

Describe 'Invoke-AddDlpCompliancePolicy' {
    It 'answers 500 and marks the item failed when the deploy fails' {
        Mock Set-CIPPDlpCompliancePolicy { "Could not deploy DLP compliance policy 'Finance DLP' to $($TenantFilter): The URL may be invalid." }
        $Response = Invoke-Deploy -Tenants 'contoso.com'
        $Response.StatusCode | Should -Be 500
        @($Response.Body.Results)[0].state | Should -Be 'error'
        @($Response.Body.Results)[0].resultText | Should -BeLike 'Could not deploy*'
    }

    It 'answers 207 when one of two tenants fails' {
        Mock Set-CIPPDlpCompliancePolicy { if ($TenantFilter -eq 'fabrikam.com') { 'Could not deploy DLP compliance policy' } else { "Created DLP compliance policy 'Finance DLP' in $TenantFilter." } }
        $Response = Invoke-Deploy -Tenants 'contoso.com', 'fabrikam.com'
        $Response.StatusCode | Should -Be 207
        @($Response.Body.Results).state | Should -Be @('success', 'error')
    }

    It 'answers 400 without deploying when the policy JSON is missing, invalid or has no name' {
        Mock Set-CIPPDlpCompliancePolicy { 'should never run' }
        foreach ($Json in @('', '{"Name":', '[1,2]', '{"ExchangeLocation":"All"}')) {
            $Response = Invoke-Deploy -Tenants 'contoso.com' -Json $Json
            $Response.StatusCode | Should -Be 400 -Because $Json
            $Response.Body.Results | Should -BeLike 'PowerShellCommand*'
        }
        Should -Invoke Set-CIPPDlpCompliancePolicy -Times 0 -Exactly
    }

    It 'never deploys an edited template as a complete snapshot' {
        Mock Set-CIPPDlpCompliancePolicy { "Updated DLP compliance policy 'Finance DLP' in $TenantFilter." }
        $null = Invoke-Deploy -Tenants 'contoso.com' -Json '{"Name":"Finance DLP","ExchangeLocation":"All","CompleteSnapshot":true}'
        Should -Invoke Set-CIPPDlpCompliancePolicy -Times 1 -Exactly -ParameterFilter { $Template.Name -eq 'Finance DLP' -and $null -eq $Template.PSObject.Properties['CompleteSnapshot'] }
    }

    It 'answers 200 when every tenant succeeds' {
        Mock Set-CIPPDlpCompliancePolicy { "Created DLP compliance policy 'Finance DLP' in $TenantFilter." }
        (Invoke-Deploy -Tenants 'contoso.com').StatusCode | Should -Be 200
    }
}

Describe 'Invoke-AddDlpCompliancePolicy: the licence a Teams or device policy needs' {
    BeforeAll {
        $script:TeamsJson = '{"Name":"Teams DLP","TeamsLocation":"All"}'
        $script:BothJson = '{"Name":"Teams and device DLP","TeamsLocation":["All"],"EndpointDlpLocation":"All"}'
    }
    BeforeEach {
        Mock Set-CIPPDlpCompliancePolicy { "Created DLP compliance policy 'Teams DLP' in $TenantFilter." }
        Mock Write-LogMessage {}
        Mock Get-CIPPTenantCapabilities {
            if ($TenantFilter -eq 'licensed.com') { [pscustomobject]@{ COMMUNICATIONS_DLP = $true; MICROSOFTENDPOINTDLP = $true } }
            elseif ($TenantFilter -eq 'teamsonly.com') { [pscustomobject]@{ COMMUNICATIONS_DLP = $true } }
            else { [pscustomobject]@{ BPOS_S_DlpAddOn = $true } }
        }
    }

    It 'deploys and names the licence Microsoft''s terms require on a tenant without it, as a warning that is not a failure' {
        $Response = Invoke-Deploy -Tenants 'contoso.com' -Json $script:TeamsJson
        $Response.StatusCode | Should -Be 200
        $Row = @($Response.Body.Results)[0]
        $Row.state | Should -Be 'warning'
        $Row.resultText | Should -BeLike "Created DLP compliance policy 'Teams DLP' in contoso.com. Microsoft's licence terms require Microsoft Purview Data Loss Prevention for Teams (*Microsoft Purview Suite for Business Premium) for this policy, which contoso.com does not have."
        Should -Invoke Set-CIPPDlpCompliancePolicy -Times 1 -Exactly
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Warning' -and $tenant -eq 'contoso.com' }
    }

    It 'checks each tenant on its own and keeps the status from the deploys' {
        Mock Set-CIPPDlpCompliancePolicy { if ($TenantFilter -eq 'fabrikam.com') { "Could not deploy DLP compliance policy 'Teams DLP' to fabrikam.com: denied" } else { "Created DLP compliance policy 'Teams DLP' in $TenantFilter." } }
        $Response = Invoke-Deploy -Tenants 'licensed.com', 'contoso.com', 'fabrikam.com' -Json $script:TeamsJson
        $Response.StatusCode | Should -Be 207
        @($Response.Body.Results).state | Should -Be @('success', 'warning', 'error')
        @($Response.Body.Results)[0].resultText | Should -Be "Created DLP compliance policy 'Teams DLP' in licensed.com."
        @($Response.Body.Results)[2].resultText | Should -Not -BeLike '*licence*'
        Should -Invoke Get-CIPPTenantCapabilities -Times 2 -Exactly
    }

    It 'names only the licence the tenant lacks, and both when it has neither' {
        $Results = @((Invoke-Deploy -Tenants 'teamsonly.com', 'contoso.com' -Json $script:BothJson).Body.Results)
        $Results[0].resultText | Should -BeLike '*require Microsoft Purview Endpoint Data Loss Prevention (*) for this policy, which teamsonly.com*'
        $Results[0].resultText | Should -Not -BeLike '*for Teams*'
        $Results[1].resultText | Should -BeLike '*require Microsoft Purview Data Loss Prevention for Teams (*) and Microsoft Purview Endpoint Data Loss Prevention (*) for this policy, which contoso.com does not have*'
    }

    It 'says the licence could not be checked, never that it is missing, when the read fails' {
        Mock Get-CIPPTenantCapabilities { throw 'Could not get a token for this tenant' }
        $Response = Invoke-Deploy -Tenants 'contoso.com' -Json $script:TeamsJson
        $Response.StatusCode | Should -Be 200
        $Row = @($Response.Body.Results)[0]
        $Row.state | Should -Be 'warning'
        $Row.resultText | Should -BeLike "*CIPP could not check whether contoso.com has Microsoft Purview Data Loss Prevention for Teams (*), which Microsoft's licence terms require for this policy: Could not get a token for this tenant."
        $Row.resultText | Should -Not -BeLike '*does not have*'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Warning' -and $LogData.NormalizedError -eq 'Could not get a token for this tenant' }
    }

    It 'preserves the skip result for a Microsoft built-in Teams policy' {
        $SkipResult = "DLP compliance policy 'Teams DLP' is a Microsoft built-in and cannot be modified $([char]0x2014) skipping in contoso.com."
        Mock Set-CIPPDlpCompliancePolicy { $SkipResult }
        $Response = Invoke-Deploy -Tenants 'contoso.com' -Json $script:TeamsJson
        $Response.StatusCode | Should -Be 200
        $Row = @($Response.Body.Results)[0]
        $Row.state | Should -Be 'success'
        $Row.resultText | Should -Be $SkipResult
        Should -Invoke Get-CIPPTenantCapabilities -Times 0 -Exactly
    }

    It 'changes nothing for an email policy and reads no licence' {
        $Response = Invoke-Deploy -Tenants 'contoso.com'
        @($Response.Body.Results)[0].state | Should -Be 'success'
        @($Response.Body.Results)[0].resultText | Should -Be "Created DLP compliance policy 'Teams DLP' in contoso.com."
        Should -Invoke Get-CIPPTenantCapabilities -Times 0 -Exactly
    }
}
