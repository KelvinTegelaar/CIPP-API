BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $useSystemMailbox) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-RemoveRemoteDomain.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function Invoke-Endpoint($Body) {
        Invoke-RemoveRemoteDomain -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'RemoveRemoteDomain' }; Headers = @{}; Body = [pscustomobject]$Body }) -TriggerMetadata $null
    }
}

Describe 'Invoke-RemoveRemoteDomain' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock New-ExoRequest { }
        Mock New-ExoRequest {
            @([pscustomobject]@{ Name = 'Default'; DomainName = '*'; Guid = 'guid-default' }, [pscustomobject]@{ Name = 'Contoso'; DomainName = 'contoso.com'; Guid = 'guid-1' })
        } -ParameterFilter { $cmdlet -eq 'Get-RemoteDomain' }
    }

    It 'requires a tenant in the body' {
        (Invoke-Endpoint @{ Identity = 'guid-1' }).StatusCode | Should -Be 400
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'returns 404 for a remote domain the tenant does not have' {
        (Invoke-Endpoint @{ tenantFilter = 'a.com'; Identity = 'guid-other' }).StatusCode | Should -Be 404
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -eq 'Remove-RemoteDomain' }
    }

    It 'deletes the remote domain and logs it' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; Identity = 'guid-1'; DomainName = 'contoso.com' }
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Remove-RemoteDomain' -and $tenantid -eq 'a.com' -and $cmdParams.Identity -eq 'guid-1' }
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Info' -and $tenant -eq 'a.com' }
    }

    It 'refuses a missing identity without calling Exchange' {
        (Invoke-Endpoint @{ tenantFilter = 'a.com' }).StatusCode | Should -Be 400
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'refuses the Default remote domain <Case>' -ForEach @(
        @{ Case = 'by name'; Body = @{ tenantFilter = 'a.com'; Identity = 'Default' } }
        @{ Case = 'by Guid, whatever domain name the caller sends'; Body = @{ tenantFilter = 'a.com'; Identity = 'guid-default'; DomainName = 'contoso.com' } }
    ) {
        $Response = Invoke-Endpoint $Body
        $Response.StatusCode | Should -Be 400
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -eq 'Remove-RemoteDomain' }
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Warning' }
    }

    It 'returns 500 and logs an error when Exchange fails' {
        Mock New-ExoRequest { throw 'Exchange said no' }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; Identity = 'guid-1' }
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Exchange said no*'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }
}
