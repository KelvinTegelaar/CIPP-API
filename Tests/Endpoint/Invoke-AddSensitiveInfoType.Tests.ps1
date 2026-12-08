BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Test-CippAccess { param($Request, [switch]$TenantList) @('AllTenants') }
    function Set-CIPPSensitiveInfoType { param($TenantFilter, $Template, $APIName, $Headers) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippBulkStatusCode.ps1')

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-SIT/Invoke-AddSensitiveInfoType.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Deploy {
        param([string[]]$Tenants)
        Invoke-AddSensitiveInfoType -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddSensitiveInfoType' }
                Headers = @{}
                Body    = [pscustomobject]@{
                    PowerShellCommand = '{"Name":"Employee ID","Pattern":"EMP-\\d{6}"}'
                    selectedTenants   = @(foreach ($Tenant in $Tenants) { [pscustomobject]@{ value = $Tenant } })
                }
            }) -TriggerMetadata $null
    }
}

Describe 'Invoke-AddSensitiveInfoType' {
    It 'answers 500 and marks the item failed when the deploy fails' {
        Mock Set-CIPPSensitiveInfoType { "Could not deploy SIT 'Employee ID' to $($TenantFilter): ClassificationRulePackageValidationException" }
        $Response = Invoke-Deploy -Tenants 'contoso.com'
        $Response.StatusCode | Should -Be 500
        @($Response.Body.Results)[0].state | Should -Be 'error'
        @($Response.Body.Results)[0].resultText | Should -BeLike 'Could not deploy*'
    }

    It 'marks a skipped deploy as failed' {
        Mock Set-CIPPSensitiveInfoType { "SIT 'Employee ID' is a Microsoft built-in and cannot be modified - skipping in $TenantFilter." }
        $Response = Invoke-Deploy -Tenants 'contoso.com'
        $Response.StatusCode | Should -Be 500
        @($Response.Body.Results)[0].state | Should -Be 'error'
    }

    It 'answers 207 when one of two tenants fails' {
        Mock Set-CIPPSensitiveInfoType { if ($TenantFilter -eq 'fabrikam.com') { 'Could not deploy SIT' } else { "Created SIT 'Employee ID' in $TenantFilter." } }
        $Response = Invoke-Deploy -Tenants 'contoso.com', 'fabrikam.com'
        $Response.StatusCode | Should -Be 207
        @($Response.Body.Results).state | Should -Be @('success', 'error')
    }

    It 'answers 200 when every tenant succeeds' {
        Mock Set-CIPPSensitiveInfoType { "Updated SIT 'Employee ID' in $TenantFilter." }
        $Response = Invoke-Deploy -Tenants 'contoso.com'
        $Response.StatusCode | Should -Be 200
        @($Response.Body.Results)[0].state | Should -Be 'success'
    }
}
