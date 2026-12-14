BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Set-CIPPCrossTenantAccess { param($TenantFilter, $PartnerTenantId, $Settings) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev) }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CippErrorStatusCode { param($ErrorRecord) 500 }
    function New-GraphGetRequest { param($uri, $tenantid, $NoAuthCheck, $AsApp) }

    $Path = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Administration/CrossTenant/Invoke-EditCrossTenantAccess.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Path -Raw)))
}

Describe 'Invoke-EditCrossTenantAccess Microsoft 365 sharing' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock Set-CIPPCrossTenantAccess { 'updated' }
    }

    It 'passes selected capabilities and trust while omitting unchanged levels' {
        $Request = @{
            Params = @{ CIPPEndpoint = 'EditCrossTenantAccess' }
            Headers = @{}
            Body = @{
                tenantFilter = 'contoso.onmicrosoft.com'
                partnerTenantId = '11111111-2222-3333-4444-555555555555'
                m365CollaborationInbound = 'allowed'
                crossTenantMailTipsAll = 'blocked'
                crossTenantCalendarAvailabilityBasic = 'unchanged'
            }
        }
        $Response = Invoke-EditCrossTenantAccess -Request $Request
        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -Be 'updated'
        Should -Invoke Set-CIPPCrossTenantAccess -Times 1 -Exactly -ParameterFilter {
            $Settings.Count -eq 2 -and $Settings.m365CollaborationInbound -eq 'allowed' -and
            $Settings.crossTenantMailTipsAll -eq 'blocked'
        }
    }

    It 'passes feature levels and drops unchanged ones and the scope fields' {
        $Request = @{
            Params  = @{ CIPPEndpoint = 'EditCrossTenantAccess' }
            Headers = @{}
            Body    = @{ tenantFilter = 'contoso.onmicrosoft.com'; freeBusy = 'limitedDetails'; freeBusyScope = 'all'; mailTips = 'unchanged'; calendarSharing = 'blocked' }
        }
        Invoke-EditCrossTenantAccess -Request $Request | Out-Null
        Should -Invoke Set-CIPPCrossTenantAccess -Times 1 -Exactly -ParameterFilter {
            $Settings.Count -eq 2 -and $Settings.freeBusy -eq 'limitedDetails' -and $Settings.calendarSharing -eq 'blocked'
        }
    }

    It 'returns an error when the capability write fails' {
        Mock Set-CIPPCrossTenantAccess { throw 'Graph denied the request' }
        $Request = @{
            Params = @{ CIPPEndpoint = 'EditCrossTenantAccess' }
            Headers = @{}
            Body = @{ tenantFilter = 'contoso.onmicrosoft.com'; crossTenantMailTipsAll = 'allowed' }
        }
        $Response = Invoke-EditCrossTenantAccess -Request $Request
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -Match 'Some changes may already have been applied'
    }
}
