# Pester tests for Set-CIPPSensitiveInfoType

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, $useSystemMailbox) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = "$($Exception.Exception.Message)" } }

    . (Join-Path $Public 'New-CIPPSitRulePackXml.ps1')
    . (Join-Path $Public 'Set-CIPPSensitiveInfoType.ps1')
}

Describe 'Set-CIPPSensitiveInfoType' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock New-ExoRequest { }
    }

    It 'reports a template whose Confidence is not a number as a failed deploy' {
        $Template = [PSCustomObject]@{ Name = 'Employee ID'; Pattern = '\bEMP\d{6}\b'; Confidence = 'high' }

        $Result = Set-CIPPSensitiveInfoType -TenantFilter 'target.onmicrosoft.com' -Template $Template -APIName 'Test'

        $Result | Should -BeLike "Could not deploy SIT 'Employee ID' to target.onmicrosoft.com:*high*"
        Should -Invoke New-ExoRequest -Times 0 -Exactly
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }
}
