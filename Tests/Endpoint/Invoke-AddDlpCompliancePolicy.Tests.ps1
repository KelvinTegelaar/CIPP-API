BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Test-CippAccess { param($Request, [switch]$TenantList) @('AllTenants') }
    function Set-CIPPDlpCompliancePolicy { param($TenantFilter, $Template, $APIName, $Headers) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippBulkStatusCode.ps1')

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
