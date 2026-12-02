BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Get-CippTable { param($tablename) @{} }
    function Test-CippTemplateWriteAccess { param($Permission, $PartitionKey, $RowKey) $script:WriteAccess }
    function Add-CIPPAzDataTableEntity { param([switch]$Force, $Entity) $script:LastEntity = $Entity }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function Get-CippErrorStatusCode { param($ErrorRecord) [System.Net.HttpStatusCode]::InternalServerError }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Email-Exchange/Transport/Invoke-AddExConnectorTemplate.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function New-TemplateRequest {
        param($Body)
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'AddExConnectorTemplate' }; Headers = @{}; Body = [pscustomobject]$Body }
    }
}

Describe 'Invoke-AddExConnectorTemplate' {
    BeforeEach {
        $script:LastEntity = $null
        $script:WriteAccess = $true
    }

    It 'creates a template from a connector row, keeping Enabled' {
        $Response = Invoke-AddExConnectorTemplate -Request (New-TemplateRequest @{
                Name              = 'Mimecast inbound'
                Guid              = 'connector-guid-from-exchange'
                cippconnectortype = 'Inbound'
                Enabled           = $false
                SenderDomains     = @('*')
                EFSkipLastIP      = $true
                Identity          = 'not stored'
            }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $script:LastEntity.RowKey | Should -Not -Be 'connector-guid-from-exchange'
        $script:LastEntity.direction | Should -Be 'Inbound'
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        $Saved.name | Should -Be 'Mimecast inbound'
        $Saved.PSObject.Properties.Name | Should -Contain 'Enabled'
        $Saved.Enabled | Should -BeFalse
        $Saved.EFSkipLastIP | Should -BeTrue
        $Saved.PSObject.Properties.Name | Should -Not -Contain 'Identity'
    }

    It 'stores the request name when the parameters do not carry one' {
        $null = Invoke-AddExConnectorTemplate -Request (New-TemplateRequest @{
                name              = 'Top level name'
                cippconnectortype = 'Outbound'
                PowerShellCommand = '{"UseMXRecord":true}'
            }) -TriggerMetadata $null
        ($script:LastEntity.JSON | ConvertFrom-Json).name | Should -Be 'Top level name'
    }

    It 'creates a new template from the form under a new GUID' {
        $Response = Invoke-AddExConnectorTemplate -Request (New-TemplateRequest @{
                name              = 'Smart host'
                cippconnectortype = 'Outbound'
                PowerShellCommand = '{"name":"Smart host","UseMXRecord":false,"SmartHosts":["mail.contoso.com"]}'
            }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $script:LastEntity.RowKey | Should -Match '^[0-9a-f-]{36}$'
        $script:LastEntity.direction | Should -Be 'Outbound'
        ($script:LastEntity.JSON | ConvertFrom-Json).SmartHosts | Should -Be @('mail.contoso.com')
    }

    It 'overwrites the given GUID when the form sends one, without storing GUID in the JSON' {
        $Response = Invoke-AddExConnectorTemplate -Request (New-TemplateRequest @{
                GUID              = 'existing-row'
                name              = 'Smart host'
                cippconnectortype = 'Outbound'
                PowerShellCommand = '{"name":"Smart host","GUID":"existing-row","cippconnectortype":"Outbound","TlsSettings":"EncryptionOnly"}'
            }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $script:LastEntity.RowKey | Should -Be 'existing-row'
        $Names = ($script:LastEntity.JSON | ConvertFrom-Json).PSObject.Properties.Name
        $Names | Should -Not -Contain 'GUID'
        $Names | Should -Not -Contain 'cippconnectortype'
        $Response.Body.Results | Should -BeLike '*updated*'
    }

    It 'refuses to overwrite when the caller may not change shared templates' {
        $script:WriteAccess = $false
        $Response = Invoke-AddExConnectorTemplate -Request (New-TemplateRequest @{
                GUID = 'existing-row'; name = 'x'; cippconnectortype = 'Inbound'; PowerShellCommand = '{"name":"x"}'
            }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 403
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'returns 400 for <Case>' -ForEach @(
        @{ Case = 'a row without a name'; Body = @{ cippconnectortype = 'Inbound' } }
        @{ Case = 'invalid JSON'; Body = @{ name = 'x'; cippconnectortype = 'Inbound'; PowerShellCommand = '{not json' } }
        @{ Case = 'a form template without a direction'; Body = @{ name = 'x'; PowerShellCommand = '{"name":"x"}' } }
        @{ Case = 'a form template without a name'; Body = @{ cippconnectortype = 'Inbound'; PowerShellCommand = '{"Comment":"x"}' } }
    ) {
        $Response = Invoke-AddExConnectorTemplate -Request (New-TemplateRequest $Body) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 400
        $script:LastEntity | Should -BeNullOrEmpty
    }
}
