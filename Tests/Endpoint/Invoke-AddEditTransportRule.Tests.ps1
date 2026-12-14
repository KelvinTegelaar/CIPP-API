BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $useSystemMailbox) }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Email-Exchange/Transport/Invoke-AddEditTransportRule.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    function New-RuleRequest {
        param($Json)
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'AddEditTransportRule' }
            Headers = @{}
            Body    = $Json | ConvertFrom-Json
        }
    }
}

Describe 'Invoke-AddEditTransportRule empty conditions' {
    BeforeEach {
        Mock New-ExoRequest { }
    }

    It 'refuses <Field> sent as <Value> instead of saving the rule without it' -ForEach @(
        @{ Field = 'SentToMemberOf'; Value = '[]' }
        @{ Field = 'SentToMemberOf'; Value = '[null]' }
        @{ Field = 'FromMemberOf'; Value = '[{"label":"Security group","value":null}]' }
        @{ Field = 'AnyOfToCcHeaderMemberOf'; Value = '["sales@contoso.com",""]' }
        @{ Field = 'ExceptIfSentToMemberOf'; Value = '[]' }
        @{ Field = 'ExceptIfFrom'; Value = '[]' }
        @{ Field = 'RecipientDomainIs'; Value = '[]' }
    ) {
        $Request = New-RuleRequest "{`"tenantFilter`":`"contoso.com`",`"Name`":`"Tag`",`"State`":`"Enabled`",`"PrependSubject`":`"[EXT] `",`"$Field`":$Value}"
        $Response = Invoke-AddEditTransportRule -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike "*'$Field'*"
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'refuses an edit that would drop a group condition' {
        $Request = New-RuleRequest '{"tenantFilter":"contoso.com","ruleId":"abc","Name":"Tag","State":"Enabled","SentToMemberOf":[]}'
        $Response = Invoke-AddEditTransportRule -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 400
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }

    It 'creates the rule with the group condition when it has a value' {
        $Request = New-RuleRequest '{"tenantFilter":"contoso.com","Name":"Tag","State":"Enabled","PrependSubject":"[EXT] ","SentToMemberOf":["sales@contoso.com"],"ExceptIfFrom":[{"label":"Jo","value":"jo@contoso.com"}]}'
        $Response = Invoke-AddEditTransportRule -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'New-TransportRule' -and $cmdParams.SentToMemberOf -eq 'sales@contoso.com' -and $cmdParams.ExceptIfFrom -eq 'jo@contoso.com'
        }
    }

    It 'sends the schedule to Exchange as dates, not Unix seconds' {
        $Request = New-RuleRequest '{"tenantFilter":"contoso.com","Name":"Tag","State":"Enabled","PrependSubject":"[EXT] ","ActivationDate":1765497600,"ExpiryDate":"2025-12-19T00:00:00Z"}'
        $Response = Invoke-AddEditTransportRule -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'New-TransportRule' -and
            $cmdParams.ActivationDate -eq [datetime]::new(2025, 12, 12, 0, 0, 0, [DateTimeKind]::Utc) -and
            $cmdParams.ExpiryDate -eq [datetime]::new(2025, 12, 19, 0, 0, 0, [DateTimeKind]::Utc)
        }
    }

    It 'still enables a rule from the list page, which sends no conditions' {
        $Request = New-RuleRequest '{"tenantFilter":"contoso.com","ruleId":"abc","Name":"Tag","Enabled":"Enabled"}'
        $Response = Invoke-AddEditTransportRule -Request $Request -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Enable-TransportRule' -and $cmdParams.Identity -eq 'abc' }
    }
}
