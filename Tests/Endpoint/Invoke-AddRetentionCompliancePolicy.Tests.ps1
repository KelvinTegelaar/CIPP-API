BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Test-CippAccess { param($Request, [switch]$TenantList) @('AllTenants') }
    function Set-CIPPRetentionCompliancePolicy { param($TenantFilter, $Template, $APIName, $Headers, [switch]$PreservationLock) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippBulkStatusCode.ps1')

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-Retention/Invoke-AddRetentionCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Deploy {
        param([string]$Extra = '')
        $Json = '{"PowerShellCommand":"{\"Name\":\"Seven years\",\"ExchangeLocation\":\"All\",\"RestrictiveRetention\":true}","selectedTenants":[{"value":"contoso.com"}]' + $Extra + '}'
        Invoke-AddRetentionCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddRetentionCompliancePolicy' }
                Headers = @{}
                Body    = $Json | ConvertFrom-Json
            }) -TriggerMetadata $null
    }
}

Describe 'Invoke-AddRetentionCompliancePolicy' {
    BeforeEach {
        Mock Set-CIPPRetentionCompliancePolicy { "Created retention compliance policy 'Seven years' in $TenantFilter." }
    }

    It 'asks for Preservation Lock when PreservationLock is true' {
        (Invoke-Deploy -Extra ',"PreservationLock":true').StatusCode | Should -Be 200
        Should -Invoke Set-CIPPRetentionCompliancePolicy -Times 1 -Exactly -ParameterFilter { $PreservationLock -and $TenantFilter -eq 'contoso.com' }
    }

    It 'does not ask for Preservation Lock when PreservationLock is <Name>' -ForEach @(
        @{ Name = 'missing'; Extra = '' }
        @{ Name = 'false'; Extra = ',"PreservationLock":false' }
        @{ Name = 'the string true'; Extra = ',"PreservationLock":"true"' }
        @{ Name = '1'; Extra = ',"PreservationLock":1' }
    ) {
        (Invoke-Deploy -Extra $Extra).StatusCode | Should -Be 200
        Should -Invoke Set-CIPPRetentionCompliancePolicy -Times 1 -Exactly -ParameterFilter { -not $PreservationLock -and $TenantFilter -eq 'contoso.com' }
    }
}
