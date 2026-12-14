BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    function New-GraphGetRequest { param($uri, $tenantid, $AsApp) }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CippErrorStatusCode { param($ErrorRecord) 500 }

    $Path = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Administration/CrossTenant/Invoke-ListCrossTenantAccessDetails.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Path -Raw)))
}

Describe 'ListCrossTenantAccessDetails' {
    BeforeEach {
        Mock New-GraphGetRequest {
            if ($uri -like '*/m365Capabilities') {
                [PSCustomObject]@{ name = 'crossTenantMailTipsAll'; inboundAccess = @{ isAllowed = $true } }
            } else {
                [PSCustomObject]@{ tenantId = 'partner'; inboundTrust = $null }
            }
        }
    }

    It 'reads the default policy and its capabilities for one tenant' {
        $Response = Invoke-ListCrossTenantAccessDetails -Request @{ Query = @{ tenantFilter = 'contoso.com' } }
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Count | Should -Be 1
        $Response.Body[0].capabilities[0].name | Should -Be 'crossTenantMailTipsAll'
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -eq 'https://graph.microsoft.com/v1.0/policies/crossTenantAccessPolicy/default/m365Capabilities' -and
            $tenantid -eq 'contoso.com' -and -not $AsApp
        }
    }

    It 'reads a named partner from the selected customer tenant' {
        $Partner = '11111111-2222-3333-4444-555555555555'
        $Response = Invoke-ListCrossTenantAccessDetails -Request @{ Query = @{ tenantFilter = 'contoso.com'; partnerTenantId = $Partner } }
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -eq "https://graph.microsoft.com/v1.0/policies/crossTenantAccessPolicy/partners/$Partner" -and
            $tenantid -eq 'contoso.com'
        }
    }

    It 'rejects missing tenants, AllTenants, and invalid partner identifiers' {
        foreach ($Query in @(
                @{},
                @{ tenantFilter = 'AllTenants' },
                @{ tenantFilter = 'contoso.com'; partnerTenantId = '../default' }
            )) {
            (Invoke-ListCrossTenantAccessDetails -Request @{ Query = $Query }).StatusCode | Should -Be 400
        }
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
    }

    It 'does not return partial data if the capability read fails' {
        Mock New-GraphGetRequest {
            if ($uri -like '*/m365Capabilities') { throw 'Graph read failed' }
            [PSCustomObject]@{ tenantId = 'partner' }
        }
        $Response = Invoke-ListCrossTenantAccessDetails -Request @{ Query = @{ tenantFilter = 'contoso.com' } }
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -Match 'Graph read failed'
    }
}
