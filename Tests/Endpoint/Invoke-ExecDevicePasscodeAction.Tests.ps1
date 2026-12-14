BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function New-GraphPOSTRequest { param($uri, $tenantid, $type, $body) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Functions/Test-IsGuid.ps1')

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/MEM/Invoke-ExecDevicePasscodeAction.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    $script:DeviceId = 'de000001-0000-4000-8000-0000000000de'

    function New-Request ([hashtable]$Extra = @{}) {
        $Body = @{ tenantFilter = 'contoso.onmicrosoft.com'; GUID = $script:DeviceId; Action = 'resetPasscode' }
        foreach ($Key in $Extra.Keys) { $Body[$Key] = $Extra[$Key] }
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecDevicePasscodeAction' }; Headers = @{}; Body = [pscustomobject]$Body }
    }
}

Describe 'Invoke-ExecDevicePasscodeAction' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock New-GraphPOSTRequest {}
    }

    It 'posts <Action> to the device and reports <Expected>' -ForEach @(
        @{ Action = 'resetPasscode'; Expected = 'Passcode reset queued*' }
        @{ Action = 'removeDevicePasscode'; Expected = 'Successfully removed passcode requirement*' }
    ) {
        $Response = Invoke-ExecDevicePasscodeAction -Request (New-Request @{ Action = $Action })
        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -BeLike $Expected
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $uri -ceq "https://graph.microsoft.com/beta/deviceManagement/managedDevices('$($script:DeviceId)')/$Action" -and
            $tenantid -ceq 'contoso.onmicrosoft.com' -and
            $type -eq 'POST' -and
            $body -ceq '{}'
        }
    }

    It 'returns 400 without calling Graph when <Case>' -ForEach @(
        @{ Case = 'Action is missing'; Body = @{ Action = $null } }
        @{ Case = 'Action is wipe'; Body = @{ Action = 'wipe' } }
        @{ Case = 'Action is retire'; Body = @{ Action = 'retire' } }
        @{ Case = 'Action is deprovision'; Body = @{ Action = 'deprovision' } }
        @{ Case = 'Action is remoteLock'; Body = @{ Action = 'remoteLock' } }
        @{ Case = 'Action is shutDown'; Body = @{ Action = 'shutDown' } }
        @{ Case = 'Action is syncDevice'; Body = @{ Action = 'syncDevice' } }
        @{ Case = 'Action carries a path'; Body = @{ Action = 'resetPasscode/wipe' } }
        @{ Case = 'Action is a list'; Body = @{ Action = @('resetPasscode', 'wipe') } }
        @{ Case = 'Action ends with a character that is not shown'; Body = @{ Action = "resetPasscode$([char]0x200B)" } }
        @{ Case = 'Action holds a soft hyphen'; Body = @{ Action = "reset$([char]0x00AD)Passcode" } }
        @{ Case = 'GUID is missing'; Body = @{ GUID = $null } }
        @{ Case = 'GUID is not a GUID'; Body = @{ GUID = 'device-1' } }
        @{ Case = 'GUID carries a path'; Body = @{ GUID = 'de000001-0000-4000-8000-0000000000de/wipe' } }
        @{ Case = 'GUID carries a bracket and a query'; Body = @{ GUID = "x')/wipe?a=('" } }
        @{ Case = 'GUID is a list'; Body = @{ GUID = @('de000001-0000-4000-8000-0000000000de', 'de000002-0000-4000-8000-0000000000de') } }
        @{ Case = 'tenantFilter is missing'; Body = @{ tenantFilter = $null } }
        @{ Case = 'tenantFilter is empty'; Body = @{ tenantFilter = '' } }
    ) {
        $Response = Invoke-ExecDevicePasscodeAction -Request (New-Request $Body)
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -Not -BeNullOrEmpty
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'returns 500 when Graph refuses the action' {
        Mock New-GraphPOSTRequest { throw 'Graph refused the request' }
        $Response = Invoke-ExecDevicePasscodeAction -Request (New-Request)
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed to execute resetPasscode*Graph refused the request'
    }
}
