BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Test-CippAccess { param($Request, [switch]$TenantList) @('AllTenants') }
    function Set-CIPPSensitivityLabel { param($TenantFilter, $Template, $APIName, $Headers) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippBulkStatusCode.ps1')

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-SensitivityLabel/Invoke-AddSensitivityLabel.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Deploy {
        param([string[]]$Tenants)
        Invoke-AddSensitivityLabel -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddSensitivityLabel' }
                Headers = @{}
                Body    = [pscustomobject]@{
                    PowerShellCommand = '{"Name":"Internal","DisplayName":"Internal","ContentType":"File, Email"}'
                    selectedTenants   = @(foreach ($Tenant in $Tenants) { [pscustomobject]@{ value = $Tenant } })
                }
            }) -TriggerMetadata $null
    }
}

Describe 'Invoke-AddSensitivityLabel' {
    It 'answers 500 and marks the item failed when the deploy fails' {
        Mock Set-CIPPSensitivityLabel { "Could not deploy sensitivity label 'Internal' to $($TenantFilter): Cannot convert value" }
        $Response = Invoke-Deploy -Tenants 'contoso.com'
        $Response.StatusCode | Should -Be 500
        @($Response.Body.Results)[0].state | Should -Be 'error'
        @($Response.Body.Results)[0].resultText | Should -BeLike 'Could not deploy*'
    }

    It 'answers 207 when one of two tenants fails' {
        Mock Set-CIPPSensitivityLabel { if ($TenantFilter -eq 'fabrikam.com') { 'Could not deploy sensitivity label' } else { "Created sensitivity label 'Internal' in $TenantFilter." } }
        $Response = Invoke-Deploy -Tenants 'contoso.com', 'fabrikam.com'
        $Response.StatusCode | Should -Be 207
        @($Response.Body.Results).state | Should -Be @('success', 'error')
    }

    It 'answers 200 when every tenant succeeds' {
        Mock Set-CIPPSensitivityLabel { "Created sensitivity label 'Internal' in $TenantFilter." }
        $Response = Invoke-Deploy -Tenants 'contoso.com'
        $Response.StatusCode | Should -Be 200
        @($Response.Body.Results)[0].state | Should -Be 'success'
    }
}
