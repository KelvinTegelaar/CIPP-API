BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams) $script:ExoCalls.Add([pscustomobject]@{ Cmdlet = $cmdlet; Params = $cmdParams; Tenant = $tenantid }) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function Get-CippBulkStatusCode { param($Total, $Failed) [System.Net.HttpStatusCode]::OK }
    function Test-CippAccess { param($Request, [switch]$TenantList) 'AllTenants' }
    function Get-CIPPTextReplacement { param($Text, $TenantFilter) $Text -replace '%tenantname%', $TenantFilter }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Email-Exchange/Transport/Invoke-AddExConnector.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function Invoke-Deploy {
        param([hashtable]$Template)
        $Body = [pscustomobject]@{
            selectedTenants   = @([pscustomobject]@{ value = 'contoso.com' })
            PowerShellCommand = ($Template | ConvertTo-Json -Compress)
        }
        Invoke-AddExConnector -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'AddExConnector' }; Headers = @{}; Body = $Body }) -TriggerMetadata $null
    }
}

Describe 'Invoke-AddExConnector' {
    BeforeEach { $script:ExoCalls = [System.Collections.Generic.List[object]]::new() }

    It 'leaves the comment out when none is given' -ForEach @(
        @{ Template = @{ cippConnectorType = 'Inbound'; Name = 'Gateway' } }
        @{ Template = @{ cippConnectorType = 'Inbound'; Name = 'Gateway'; Comment = '' } }
        @{ Template = @{ cippConnectorType = 'Inbound'; Name = 'Gateway'; Comment = $null } }
    ) {
        $null = Invoke-Deploy -Template $Template
        $script:ExoCalls[0].Cmdlet | Should -Be 'New-Inboundconnector'
        $script:ExoCalls[0].Params.PSObject.Properties.Name | Should -Be @('Name')
    }

    It 'keeps a supplied comment and resolves its variables per tenant' {
        $null = Invoke-Deploy -Template @{ cippConnectorType = 'Inbound'; Name = 'Gateway'; Comment = 'For %tenantname%'; GUID = 'g1' }
        $Params = $script:ExoCalls[0].Params
        $Params.Comment | Should -Be 'For contoso.com'
        $Params.PSObject.Properties.Name | Should -Not -Contain 'GUID'
    }

    It 'sends sender rewriting only for on-premises connectors' {
        $null = Invoke-Deploy -Template @{ cippConnectorType = 'Outbound'; Name = 'Partner'; ConnectorType = 'Partner'; SenderRewritingEnabled = $true }
        $null = Invoke-Deploy -Template @{ cippConnectorType = 'Outbound'; Name = 'Hybrid'; ConnectorType = 'OnPremises'; SenderRewritingEnabled = $true }
        $script:ExoCalls[0].Params.PSObject.Properties.Name | Should -Not -Contain 'SenderRewritingEnabled'
        $script:ExoCalls[1].Params.SenderRewritingEnabled | Should -BeTrue
    }
}
