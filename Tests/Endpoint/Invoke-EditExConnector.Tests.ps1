BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $UseSystemMailbox) $script:ExoCalls.Add([pscustomobject]@{ Cmdlet = $cmdlet; Params = $cmdParams; Tenant = $tenantid }) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function Get-CippErrorStatusCode { param($ErrorRecord) [System.Net.HttpStatusCode]::InternalServerError }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Email-Exchange/Transport/Invoke-EditExConnector.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function New-EditRequest {
        param($Body, $Query = @{})
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'EditExConnector' }; Headers = @{}; Query = [pscustomobject]$Query; Body = $Body }
    }
}

Describe 'Invoke-EditExConnector' {
    BeforeEach { $script:ExoCalls = [System.Collections.Generic.List[object]]::new() }

    It 'enables a connector from the row action body' {
        $Response = Invoke-EditExConnector -Request (New-EditRequest -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; State = 'Enable'; GUID = 'g1'; Type = 'Inbound' })) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $script:ExoCalls.Count | Should -Be 1
        $script:ExoCalls[0].Cmdlet | Should -Be 'Set-InboundConnector'
        $script:ExoCalls[0].Params.Keys | Sort-Object | Should -Be @('Enabled', 'Identity')
        $script:ExoCalls[0].Params.Enabled | Should -BeTrue
        $Response.Body.Results | Should -Be 'Set Connector g1 to Enable'
    }

    It 'disables a connector from query parameters, matching the lower-case row type' {
        $Response = Invoke-EditExConnector -Request (New-EditRequest -Body $null -Query @{ tenantFilter = 'contoso.com'; State = 'Disable'; GUID = 'g2'; Type = 'outbound' }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $script:ExoCalls[0].Cmdlet | Should -Be 'Set-outboundConnector'
        $script:ExoCalls[0].Params.Enabled | Should -BeFalse
    }

    It 'passes only the supplied fields for the connector direction' {
        $Body = [pscustomobject]@{
            tenantFilter     = 'contoso.com'
            GUID             = 'g3'
            Type             = 'Inbound'
            Name             = 'Partner'
            RequireTls       = $true
            SenderIPAddresses = @('1.2.3.4')
            SmartHosts       = @('mail.contoso.com')
        }
        $Response = Invoke-EditExConnector -Request (New-EditRequest -Body $Body) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $Params = $script:ExoCalls[0].Params
        $Params.Keys | Sort-Object | Should -Be @('Identity', 'Name', 'RequireTls', 'SenderIPAddresses')
        $Params.SenderIPAddresses | Should -Be @('1.2.3.4')
    }

    It 'passes outbound validation modes and sender rewriting' {
        $Body = [pscustomobject]@{
            tenantFilter           = 'contoso.com'
            GUID                   = 'g5'
            Type                   = 'Outbound'
            MtaStsMode             = 'None'
            SmtpDaneMode           = 'Mandatory'
            SenderRewritingEnabled = $true
            TrustedOrganizations   = @('fabrikam.onmicrosoft.com')
        }
        $Response = Invoke-EditExConnector -Request (New-EditRequest -Body $Body) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $Params = $script:ExoCalls[0].Params
        $Params.Keys | Sort-Object | Should -Be @('Identity', 'MtaStsMode', 'SenderRewritingEnabled', 'SmtpDaneMode')
        $Params.SmtpDaneMode | Should -Be 'Mandatory'
    }

    It 'clears inbound accepted domains and trusted organisations with empty arrays' {
        $Body = [pscustomobject]@{
            tenantFilter              = 'contoso.com'
            GUID                      = 'g6'
            Type                      = 'Inbound'
            AssociatedAcceptedDomains = @('contoso.com')
            TrustedOrganizations      = @()
        }
        $null = Invoke-EditExConnector -Request (New-EditRequest -Body $Body) -TriggerMetadata $null
        $Params = $script:ExoCalls[0].Params
        $Params.AssociatedAcceptedDomains | Should -Be @('contoso.com')
        , $Params.TrustedOrganizations | Should -BeOfType [string[]]
        $Params.TrustedOrganizations.Count | Should -Be 0
    }

    It 'sends an emptied EFSkipIPs list as an empty array so Exchange clears it' {
        $Body = '{"tenantFilter":"contoso.com","GUID":"g4","Type":"Inbound","EFSkipLastIP":false,"EFSkipIPs":[],"EFUsers":null}' | ConvertFrom-Json
        $Response = Invoke-EditExConnector -Request (New-EditRequest -Body $Body) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $Params = $script:ExoCalls[0].Params
        $Params.ContainsKey('EFSkipIPs') | Should -BeTrue
        $Params.ContainsKey('EFUsers') | Should -BeTrue
        , $Params.EFSkipIPs | Should -BeOfType [string[]]
        $Params.EFSkipIPs.Count | Should -Be 0
        , $Params.EFUsers | Should -BeOfType [string[]]
        ($Params | ConvertTo-Json -Compress) | Should -Match '"EFSkipIPs":\[\]'
    }

    It 'clears a blank text field instead of sending an empty string' {
        $Body = [pscustomobject]@{ tenantFilter = 'contoso.com'; GUID = 'g5'; Type = 'Outbound'; TlsDomain = ''; TlsSettings = 'EncryptionOnly' }
        $null = Invoke-EditExConnector -Request (New-EditRequest -Body $Body) -TriggerMetadata $null
        $Params = $script:ExoCalls[0].Params
        $Params.ContainsKey('TlsDomain') | Should -BeTrue
        $Params.TlsDomain | Should -BeNullOrEmpty
        $Params.TlsSettings | Should -Be 'EncryptionOnly'
    }

    It 'returns 400 for <Case>' -ForEach @(
        @{ Case = 'a missing GUID'; Body = @{ tenantFilter = 'contoso.com'; State = 'Enable'; Type = 'Inbound' } }
        @{ Case = 'an unknown type'; Body = @{ tenantFilter = 'contoso.com'; State = 'Enable'; GUID = 'g'; Type = 'Sideways' } }
        @{ Case = 'no state and no settings'; Body = @{ tenantFilter = 'contoso.com'; GUID = 'g'; Type = 'Inbound' } }
        @{ Case = 'an empty name'; Body = @{ tenantFilter = 'contoso.com'; GUID = 'g'; Type = 'Inbound'; Name = ' ' } }
    ) {
        $Response = Invoke-EditExConnector -Request (New-EditRequest -Body ([pscustomobject]$Body)) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 400
        $script:ExoCalls.Count | Should -Be 0
    }

    It 'returns the mapped error status when Exchange fails' {
        function New-ExoRequest { throw 'boom' }
        $Response = Invoke-EditExConnector -Request (New-EditRequest -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; State = 'Enable'; GUID = 'g'; Type = 'Inbound' })) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 500
    }
}
