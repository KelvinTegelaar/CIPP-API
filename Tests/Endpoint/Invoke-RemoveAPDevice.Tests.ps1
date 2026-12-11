# Without a tenant the delete would run against the partner tenant's own Autopilot devices.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-RemoveAPDevice.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function New-GraphPOSTRequest { param($uri, $tenantid, $body, $type) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) }

    . $FunctionPath
}

Describe 'Invoke-RemoveAPDevice' {
    BeforeEach {
        Mock -CommandName New-GraphPOSTRequest -MockWith { }
        Mock -CommandName Write-LogMessage -MockWith { }
    }

    It 'refuses a request without a tenant and calls nothing' -ForEach @(@{ Tenant = $null }, @{ Tenant = 'null' }) {
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'RemoveAPDevice' }; Headers = @{}; Query = @{}; Body = [pscustomobject]@{ ID = 'ap-guid'; tenantFilter = $Tenant } }
        $Response = Invoke-RemoveAPDevice -Request $Request

        $Response.StatusCode | Should -Be 400
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'deletes the device in the named tenant' {
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'RemoveAPDevice' }; Headers = @{}; Query = @{}; Body = [pscustomobject]@{ ID = 'ap-guid'; tenantFilter = 'contoso.com' } }
        $Response = Invoke-RemoveAPDevice -Request $Request

        $Response.StatusCode | Should -Be 200
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $type -eq 'DELETE' -and $tenantid -eq 'contoso.com' -and $uri -like '*/windowsAutopilotDeviceIdentities/ap-guid' }
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $type -eq 'POST' -and $tenantid -eq 'contoso.com' -and $uri -like '*/windowsAutopilotSettings/sync' }
    }

    It 'still reports the delete when Microsoft refuses the sync' {
        Mock -CommandName New-GraphPOSTRequest -ParameterFilter { $type -eq 'POST' } -MockWith { throw 'Too many requests' }
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'RemoveAPDevice' }; Headers = @{}; Query = @{}; Body = [pscustomobject]@{ ID = 'ap-guid'; tenantFilter = 'contoso.com' } }
        $Response = Invoke-RemoveAPDevice -Request $Request

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -BeLike 'Deleted autopilot device ap-guid*did not accept the Autopilot sync*'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Warning' }
    }

    It 'reports the failed delete and starts no sync' {
        Mock -CommandName New-GraphPOSTRequest -ParameterFilter { $type -eq 'DELETE' } -MockWith { throw 'Resource not found' }
        Mock -CommandName Get-CippException -MockWith { [pscustomobject]@{ NormalizedError = 'Resource not found' } }
        $Request = [pscustomobject]@{ Params = @{ CIPPEndpoint = 'RemoveAPDevice' }; Headers = @{}; Query = @{}; Body = [pscustomobject]@{ ID = 'ap-guid'; tenantFilter = 'contoso.com' } }
        $Response = Invoke-RemoveAPDevice -Request $Request

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -Be 'Failed to delete device ap-guid: Resource not found'
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly -ParameterFilter { $type -eq 'POST' }
    }
}
