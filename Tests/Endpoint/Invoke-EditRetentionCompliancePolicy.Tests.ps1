BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$AsApp, $useSystemMailbox) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-Retention/Invoke-EditRetentionCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Edit {
        param([string]$Json)
        Invoke-EditRetentionCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'EditRetentionCompliancePolicy' }
                Headers = @{}
                Query   = [pscustomobject]@{}
                Body    = $Json | ConvertFrom-Json
            }) -TriggerMetadata $null
    }
}

Describe 'Invoke-EditRetentionCompliancePolicy' {
    BeforeEach {
        Mock New-ExoRequest {}
    }

    It 'refuses Preservation Lock and sends nothing (RestrictiveRetention <Value>)' -ForEach @(
        @{ Value = 'true' }
        @{ Value = 'false' }
        @{ Value = '"true"' }
    ) {
        $Response = Invoke-Edit -Json ('{"tenantFilter":"contoso.com","Identity":"Seven years","parameters":{"RestrictiveRetention":' + $Value + '}}')

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike 'Preservation Lock cannot be changed here.*'
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'still enables a policy and passes other parameters on' {
        $Response = Invoke-Edit -Json '{"tenantFilter":"contoso.com","Identity":"Seven years","State":"enable","parameters":{"Comment":"Kept"}}'

        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'Set-RetentionCompliancePolicy' -and $tenantid -eq 'contoso.com' -and $cmdParams['Identity'] -eq 'Seven years' -and
            $cmdParams['Enabled'] -eq $true -and $cmdParams['Comment'] -eq 'Kept' -and -not $cmdParams.ContainsKey('RestrictiveRetention')
        }
    }
}
