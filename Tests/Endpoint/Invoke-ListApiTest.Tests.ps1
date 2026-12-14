BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function New-CIPPAzRestRequest {}
    function Get-CippRequestContext {}

    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Core/Invoke-ListApiTest.ps1')

    $script:OriginalDebug = [System.Environment]::GetEnvironmentVariable('DEBUG_ENV_VARS')
    $script:OriginalPlaceholder = [System.Environment]::GetEnvironmentVariable('CIPP_TEST_PLACEHOLDER')
}

AfterAll {
    [System.Environment]::SetEnvironmentVariable('DEBUG_ENV_VARS', $script:OriginalDebug)
    [System.Environment]::SetEnvironmentVariable('CIPP_TEST_PLACEHOLDER', $script:OriginalPlaceholder)
}

Describe 'Invoke-ListApiTest' {
    BeforeEach {
        Mock Get-CippRequestContext { [pscustomobject]@{ InvocationId = 'invocation-1'; AllowedTenants = @('tenant-1'); AllowedGroups = $null; GroupsVisibleByTenant = $false; CachedUserRoleCount = 0 } }
        Mock New-CIPPAzRestRequest { 'resource-graph-result' }
        $script:Request = @{
            Method  = 'GET'
            Url     = 'https://cipp.example.com/api/ListApiTest?example=1'
            Query   = @{ example = '1' }
            Params  = @{ CIPPEndpoint = 'ListApiTest' }
            Headers = @{ authorization = 'Bearer placeholder-header-value'; 'x-ms-token-aad-access-token' = 'placeholder-token-value' }
            Body    = @{ note = 'placeholder-body-value' }
        }
        $script:TriggerMetadata = @{ Headers = @{ cookie = 'placeholder-cookie-value' } }
    }

    It 'returns the tenant scope of the request and nothing else' {
        $Response = Invoke-ListApiTest -Request $script:Request -TriggerMetadata $script:TriggerMetadata

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        @($Response.Body.Keys | Sort-Object) | Should -Be @('AllowedGroups', 'AllowedTenants', 'RequestContext')
        $Response.Body.AllowedTenants | Should -Be @('tenant-1')
        $Response.Body.RequestContext.InvocationId | Should -Be 'invocation-1'
    }

    It 'returns no request header, body or environment value, with DEBUG_ENV_VARS <_>' -ForEach @('true', $null) {
        [System.Environment]::SetEnvironmentVariable('DEBUG_ENV_VARS', $_)
        [System.Environment]::SetEnvironmentVariable('CIPP_TEST_PLACEHOLDER', 'placeholder-environment-value')

        $Response = Invoke-ListApiTest -Request $script:Request -TriggerMetadata $script:TriggerMetadata

        $Json = $Response.Body | ConvertTo-Json -Depth 10
        $Json | Should -Not -Match 'placeholder-'
        Should -Invoke New-CIPPAzRestRequest -Times 0 -Exactly
    }
}
