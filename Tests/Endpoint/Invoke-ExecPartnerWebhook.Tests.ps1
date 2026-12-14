# Pester tests for the test-validation request on Invoke-ExecPartnerWebhook.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Get-CIPPPartnerTenantList { }
    function New-GraphGetRequest { param($uri, $tenantid, $NoAuthCheck, $scope) }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Core/Invoke-ExecPartnerWebhook.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function New-Request {
        param($CorrelationId)
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecPartnerWebhook' }; Headers = @{}; Query = [pscustomobject]@{ Action = 'ValidateTest'; CorrelationId = $CorrelationId }; Body = $null }
    }
}

Describe 'ExecPartnerWebhook ValidateTest' {
    BeforeEach {
        $env:TenantID = 'partner-tenant-id'
        Mock New-GraphGetRequest { [pscustomobject]@{ status = 'completed' } }
    }

    It 'refuses <Name> without calling Partner Center' -ForEach @(
        @{ Name = 'a CorrelationId that walks up the path'; CorrelationId = '../../../../v1/customers' }
        @{ Name = 'a CorrelationId followed by a path'; CorrelationId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/../x' }
    ) {
        $Response = Invoke-ExecPartnerWebhook -Request (New-Request -CorrelationId $CorrelationId)

        $Response.StatusCode | Should -Be 400
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
    }

    It 'answers the request the page sends before a test has run, with <Name>' -ForEach @(
        @{ Name = 'no CorrelationId'; CorrelationId = $null }
        @{ Name = 'an empty CorrelationId'; CorrelationId = '' }
    ) {
        $Response = Invoke-ExecPartnerWebhook -Request (New-Request -CorrelationId $CorrelationId)

        $Response.StatusCode | Should -Be 200
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -eq 'https://api.partnercenter.microsoft.com/webhooks/v1/registration/validationEvents/'
        }
    }

    It 'reads the validation event for the id Send Test returned' {
        $Response = Invoke-ExecPartnerWebhook -Request (New-Request -CorrelationId 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.status | Should -Be 'completed'
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -eq 'https://api.partnercenter.microsoft.com/webhooks/v1/registration/validationEvents/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' -and $tenantid -eq 'partner-tenant-id'
        }
    }
}
