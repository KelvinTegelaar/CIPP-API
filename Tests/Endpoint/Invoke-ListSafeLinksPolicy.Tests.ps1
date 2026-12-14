# Pester tests for Invoke-ListSafeLinksPolicy.
# Microsoft's Built-In Protection Policy has no Safe Links rule; its rule comes from Get-ATPBuiltInProtectionRule.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Safe-Links-Policy/Invoke-ListSafeLinksPolicy.ps1'

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-NormalizedError { param($Message) $Message }

    . $FunctionPath
}

Describe 'Invoke-ListSafeLinksPolicy' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock New-ExoRequest {
            switch ($cmdlet) {
                'Get-SafeLinksPolicy' {
                    [pscustomobject]@{ Name = 'Built-In Protection Policy'; IsBuiltInProtection = $true }
                    [pscustomobject]@{ Name = 'Orphan Policy'; IsBuiltInProtection = $false }
                }
            }
        }
        $Response = Invoke-ListSafeLinksPolicy -Request ([pscustomobject]@{ Query = [pscustomobject]@{ tenantfilter = 'contoso.com' }; Headers = @{}; Params = @{ CIPPEndpoint = 'ListSafeLinksPolicy' } })
        $script:Body = @($Response.Body)
        $script:Rows = @{}
        foreach ($Row in $Response.Body) { $script:Rows[$Row.PolicyName] = $Row }
    }

    It 'shows the built-in protection policy as built in, on and applied last' {
        $Row = $script:Rows['Built-In Protection Policy']
        $Row.IsBuiltIn | Should -BeTrue
        $Row.State | Should -Be 'Enabled'
        $Row.Priority | Should -Be 'Lowest'
        $Row.ConfigurationStatus | Should -Be 'Built-In Protection'
    }

    It 'returns the built-in protection policy last so the priority column stays numeric' {
        $script:Body[-1].PolicyName | Should -Be 'Built-In Protection Policy'
    }

    It 'still flags a custom policy without a rule' {
        $script:Rows['Orphan Policy'].ConfigurationStatus | Should -Be 'Policy Only (Missing Rule)'
        $script:Rows['Orphan Policy'].IsBuiltIn | Should -BeFalse
    }
}
