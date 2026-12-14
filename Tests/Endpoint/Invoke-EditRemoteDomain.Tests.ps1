BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function Set-CIPPRemoteDomain { param($TenantFilter, $Settings, $APIName, $Headers, [switch]$ExistingOnly) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-EditRemoteDomain.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)

    function Invoke-Endpoint($Body) {
        Invoke-EditRemoteDomain -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'EditRemoteDomain' }; Headers = @{}; Body = [pscustomobject]$Body }) -TriggerMetadata $null
    }
}

Describe 'Invoke-EditRemoteDomain' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock Set-CIPPRemoteDomain { 'Updated remote domain contoso.com.' }
    }

    It 'requires a domain name' {
        (Invoke-Endpoint @{ tenantFilter = 'a.com' }).StatusCode | Should -Be 400
        Should -Invoke Set-CIPPRemoteDomain -Times 0 -Exactly
    }

    It 'requires a tenant in the body' {
        (Invoke-Endpoint @{ DomainName = 'contoso.com' }).StatusCode | Should -Be 400
        Should -Invoke Set-CIPPRemoteDomain -Times 0 -Exactly
    }

    It 'updates the remote domain in the tenant without allowing a create' {
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; DomainName = 'contoso.com'; AutoForwardEnabled = $false }
        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -Be 'Updated remote domain contoso.com.'
        Should -Invoke Set-CIPPRemoteDomain -Times 1 -Exactly -ParameterFilter { $TenantFilter -eq 'a.com' -and $ExistingOnly -and $Settings.AutoForwardEnabled -eq $false }
    }

    It 'returns <Status> and logs a <Severity> when the helper throws <Case>' -ForEach @(
        @{ Case = 'not found'; Status = 404; Severity = 'Warning'; Exception = [System.Management.Automation.ItemNotFoundException]::new('No remote domain for contoso.com was found.') }
        @{ Case = 'refused input'; Status = 400; Severity = 'Warning'; Exception = [System.ArgumentException]::new('bad type') }
        @{ Case = 'an Exchange failure'; Status = 500; Severity = 'Error'; Exception = [System.Exception]::new('Exchange said no') }
    ) {
        Mock Set-CIPPRemoteDomain { throw $Exception }
        $Response = Invoke-Endpoint @{ tenantFilter = 'a.com'; DomainName = 'contoso.com' }
        $Response.StatusCode | Should -Be $Status
        $Response.Body.Results | Should -BeLike 'Could not update remote domain contoso.com.*'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $tenant -eq 'a.com' -and $sev -eq $Severity }
    }
}
