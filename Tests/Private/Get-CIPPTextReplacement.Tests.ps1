# Pester tests for Get-CIPPTextReplacement.
#
# Custom variables carry a declared type (string, integer, boolean, json). A typed variable that
# fills an entire JSON string slot is written as a JSON literal, so a numeric Intune setting receives
# 300 rather than "300" and behaves like a value typed into the template by hand.
#
# The type drives that, not the caller's -EscapeForJson switch, because a type is something an
# operator opts into on one variable. The critical property these tests protect is that every
# variable which predates typing - and anything typed 'string' - produces byte-identical output to
# before, on every caller.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $BackendRoot 'Modules/CIPPCore/Public/Get-CIPPTextReplacement.ps1'
    if (-not (Test-Path $FunctionPath)) { throw "Could not locate Get-CIPPTextReplacement.ps1 at $FunctionPath" }

    function Get-CIPPTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPSchemaExtensions { }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Get-CIPPTenantGroupVariables { param($CustomerId) $script:GroupVariables }
    function Write-LogMessage { param($API, $tenant, $message, $sev) }

    . $FunctionPath
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/TenantGroups/Merge-CIPPListVariableValue.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Tools/Convert-AzureAdObjectIdToSid.ps1')

    # A CippReplacemap row. Omitting -VariableType produces a row shaped like the ones that existed
    # before typing, which is what the backwards compatibility tests need.
    function New-VariableRow {
        param(
            [Parameter(Mandatory = $true)][string]$Name,
            [Parameter(Mandatory = $true)]$Value,
            [string]$VariableType
        )
        $Row = [pscustomobject]@{ RowKey = $Name; Value = $Value }
        if ($PSBoundParameters.ContainsKey('VariableType')) {
            $Row | Add-Member -NotePropertyName 'VariableType' -NotePropertyValue $VariableType
        }
        return $Row
    }

    function Test-IsValidJson {
        param([string]$Text)
        try { $null = $Text | ConvertFrom-Json -ErrorAction Stop; return $true } catch { return $false }
    }

    # Tenant rows come back under the first tenant partition the query names, as the table would return them.
    function Get-MockVariableRows {
        param($Filter)
        $Partition = @([regex]::Matches($Filter, "PartitionKey eq '([^']+)'").ForEach({ $_.Groups[1].Value }).Where({ $_ -ne 'AllTenants' }))[0]
        @($script:GlobalRows) + @(if ($Partition) { $script:TenantRows | ForEach-Object { $_ | Add-Member -NotePropertyName PartitionKey -NotePropertyValue $Partition -Force -PassThru } })
    }

    # A row written before the Value column existed, or one saved empty.
    function New-ValuelessRow {
        param([Parameter(Mandatory = $true)][string]$Name)
        [pscustomobject]@{ RowKey = $Name }
    }
}

Describe 'Get-CIPPTextReplacement' {
    BeforeEach {
        $script:GlobalRows = @()
        $script:TenantRows = @()
        $script:GroupVariables = @{}
        $script:CIPPVariableMemo = $null

        Mock -CommandName Get-CIPPTable -MockWith { @{} }
        Mock -CommandName Get-Tenants -MockWith {
            [pscustomobject]@{
                customerId        = '11111111-1111-1111-1111-111111111111'
                defaultDomainName = 'contoso.onmicrosoft.com'
                initialDomainName = 'contoso.onmicrosoft.com'
                displayName       = 'Contoso Ltd'
            }
        }
        # One query returns every partition; the function splits global from tenant rows by PartitionKey.
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
            param($Filter)
            Get-MockVariableRows -Filter $Filter
        }
    }

    Context 'typed variables are written as JSON literals' {
        BeforeEach {
            $script:GlobalRows = @(
                New-VariableRow -Name 'lockseconds' -Value '300' -VariableType 'integer'
                New-VariableRow -Name 'ratio' -Value ' 1.5 ' -VariableType 'integer'
                New-VariableRow -Name 'requirepw' -Value 'true' -VariableType 'boolean'
                New-VariableRow -Name 'allowedapps' -Value '["word.exe","excel.exe"]' -VariableType 'json'
            )
        }

        It 'writes an integer variable as a number with -EscapeForJson' {
            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%lockseconds%"}' -EscapeForJson
            $Result | Should -Be '{"v":300}'
            ($Result | ConvertFrom-Json).v | Should -BeOfType [long]
        }

        It 'writes an integer variable as a number without -EscapeForJson' {
            # The declared type decides, so callers that never opted into JSON escaping still get the
            # correct literal.
            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%lockseconds%"}'
            $Result | Should -Be '{"v":300}'
        }

        It 'writes a decimal number variable as a number' {
            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%ratio%"}' -EscapeForJson
            $Result | Should -Be '{"v":1.5}'
        }

        It 'writes a boolean variable as true or false' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%requirepw%"}' -EscapeForJson |
                Should -Be '{"v":true}'
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%requirepw%"}' |
                Should -Be '{"v":true}'
        }

        It 'writes a json variable as structure' {
            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%allowedapps%"}' -EscapeForJson
            (Test-IsValidJson $Result) | Should -BeTrue
            @(($Result | ConvertFrom-Json).v) | Should -Be @('word.exe', 'excel.exe')
        }

        It 'only unquotes a variable that fills the whole slot' {
            # Embedded in a longer string the variable is still part of that string.
            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"waits %lockseconds% seconds"}' -EscapeForJson
            $Result | Should -Be '{"v":"waits 300 seconds"}'
            ($Result | ConvertFrom-Json).v | Should -BeOfType [string]
        }
    }

    Context 'a json variable keeps its top-level array shape' {
        # ConvertFrom-Json enumerates a top-level array, so a one-element array used to collapse to
        # its lone object and an empty one to null. Graph then rejected any collection setting fed
        # by the variable whenever a tenant needed exactly one entry - issue #356, Edge
        # ExtensionInstallAllowlist being the reported case.
        It 'keeps the brackets on a single-element array' {
            $Value = '[{"@odata.type":"#microsoft.graph.deviceManagementConfigurationStringSettingValue","settingValueTemplateReference":null,"value":"jbkfoedolllekgbhcbcoahefnbanhhlh"}]'
            $script:GlobalRows = @(New-VariableRow -Name 'extallowlist' -Value $Value -VariableType 'json')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"simpleSettingCollectionValue":"%extallowlist%"}' -EscapeForJson |
                Should -Be ('{{"simpleSettingCollectionValue":{0}}}' -f $Value)
        }

        It 'keeps an empty array empty rather than null' {
            $script:GlobalRows = @(New-VariableRow -Name 'extallowlist' -Value '[]' -VariableType 'json')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%extallowlist%"}' -EscapeForJson |
                Should -Be '{"v":[]}'
        }

        It 'leaves a top-level object a bare object' {
            $script:GlobalRows = @(New-VariableRow -Name 'single' -Value '{"a":1}' -VariableType 'json')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%single%"}' -EscapeForJson |
                Should -Be '{"v":{"a":1}}'
        }
    }

    Context 'existing types used as an array element are not spliced' {
        BeforeEach {
            $script:GlobalRows = @(
                New-VariableRow -Name 'jsonlist' -Value '["Site A","Site B"]' -VariableType 'json'
                New-VariableRow -Name 'jsonempty' -Value '[]' -VariableType 'json'
                New-VariableRow -Name 'commalist' -Value 'Site A, Site B'
                New-VariableRow -Name 'count' -Value '5' -VariableType 'integer'
                New-VariableRow -Name 'unknowntype' -Value 'Site A' -VariableType 'somethingelse'
            )
        }

        It 'nests a json array that fills an array element' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":["%jsonlist%"]}' -EscapeForJson |
                Should -Be '{"v":[["Site A","Site B"]]}'
        }

        It 'nests an empty json array that fills an array element' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":["x", "%jsonempty%"]}' -EscapeForJson |
                Should -Be '{"v":["x", []]}'
        }

        It 'keeps a comma separated string as one element' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":["%commalist%"]}' -EscapeForJson |
                Should -Be '{"v":["Site A, Site B"]}'
        }

        It 'writes an integer array element as a number' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":[1,"%count%"]}' -EscapeForJson |
                Should -Be '{"v":[1,5]}'
        }

        It 'escapes a json variable embedded in a longer string' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"sites: %jsonlist%"}' -EscapeForJson |
                Should -Be '{"v":"sites: [\"Site A\",\"Site B\"]"}'
        }

        It 'treats an unrecognised type as a string' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":["%unknowntype%"],"w":"%unknowntype%"}' -EscapeForJson |
                Should -Be '{"v":["Site A"],"w":"Site A"}'
        }
    }

    Context 'a list variable expands to multiple values' {
        BeforeEach {
            $script:GlobalRows = @(
                New-VariableRow -Name 'sites' -Value '["Site A","Site \"B\""]' -VariableType 'list'
                New-VariableRow -Name 'none' -Value '[]' -VariableType 'list'
                New-VariableRow -Name 'broken' -Value 'Site A, Site B' -VariableType 'list'
            )
        }

        It 'splices its items into the array it is an element of' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":["x", "%sites%", "y"]}' -EscapeForJson |
                Should -Be '{"v":["x", "Site A","Site \"B\"", "y"]}'
        }

        It 'writes the array when it fills the whole value' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%sites%"}' -EscapeForJson |
                Should -Be '{"v":["Site A","Site \"B\""]}'
        }

        It 'removes the element when the list is empty, wherever it sits' {
            $Cases = [ordered]@{
                '{"v":["%none%"]}'           = '{"v":[]}'
                '{"v":[ "%none%", "y"]}'     = '{"v":[ "y"]}'
                '{"v":["x", "%none%", "y"]}' = '{"v":["x", "y"]}'
                '{"v":["x","%none%"]}'       = '{"v":["x"]}'
                '{"v":"%none%"}'             = '{"v":[]}'
            }
            foreach ($Case in $Cases.GetEnumerator()) {
                Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Case.Key -EscapeForJson | Should -Be $Case.Value
            }
        }

        It 'comma-joins its items inside a longer string' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"sites: %sites%"}' -EscapeForJson |
                Should -Be '{"v":"sites: Site A, Site \"B\""}'
        }

        It 'writes the array into an array entry object rather than repeating it' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":[{"value":"%sites%"}]}' -EscapeForJson |
                Should -Be '{"v":[{"value":["Site A","Site \"B\""]}]}'
        }

        It 'falls back to a string when the value is not a JSON array' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":["%broken%"]}' -EscapeForJson |
                Should -Be '{"v":["Site A, Site B"]}'
        }
    }

    Context 'a collection variable repeats the array entry holding it' {
        BeforeEach {
            $script:GlobalRows = @(
                New-VariableRow -Name 'tenants' -Value '["Site A","Site \"B\""]' -VariableType 'collection'
                New-VariableRow -Name 'none' -Value '[]' -VariableType 'collection'
            )
        }

        It 'repeats a settings catalog collection entry once per item' {
            $Item = '{"@odata.type":"#microsoft.graph.deviceManagementConfigurationStringSettingValue","settingValueTemplateReference":null,"value":"%TENANTS%"}'
            $Fixed = $Item.Replace('%TENANTS%', 'fixed')
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text ('{{"simpleSettingCollectionValue": [ {0}, {1} ]}}' -f $Fixed, $Item) -EscapeForJson |
                Should -Be ('{{"simpleSettingCollectionValue": [ {0}, {1},{2} ]}}' -f $Fixed, $Item.Replace('"%TENANTS%"', '"Site A"'), $Item.Replace('"%TENANTS%"', '"Site \"B\""'))
        }

        It 'fills every property of the entry that holds it' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"values":[{"name":"%tenants%","value":"%tenants%"}]}' -EscapeForJson |
                Should -Be '{"values":[{"name":"Site A","value":"Site A"},{"name":"Site \"B\"","value":"Site \"B\""}]}'
        }

        It 'removes the entry when the list is empty' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":[{"value":"x"}, {"value":"%none%"}]}' -EscapeForJson |
                Should -Be '{"v":[{"value":"x"}]}'
        }

        It 'behaves as a list everywhere else' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"a":["x", "%tenants%"],"b":"%tenants%","c":"sites: %tenants%"}' -EscapeForJson |
                Should -Be '{"a":["x", "Site A","Site \"B\""],"b":["Site A","Site \"B\""],"c":"sites: Site A, Site \"B\""}'
        }
    }

    Context 'an unsaved preview variable' {
        It 'resolves for this call only, over the stored value' {
            $script:GlobalRows = @(New-VariableRow -Name 'site' -Value 'Stored')
            $Preview = @{ Name = 'site'; Value = 'Unsaved'; VariableType = 'string' }

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%site%' -PreviewVariable $Preview | Should -Be 'Unsaved'
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%site%' | Should -Be 'Stored'
        }

        It 'leaves tenant tokens as typed without a tenant' {
            $Preview = @{ Name = 'site'; Value = '%tenantid%'; VariableType = 'string' }
            Get-CIPPTextReplacement -TenantFilter '' -Text '%site%' -PreviewVariable $Preview | Should -Be '%tenantid%'
            Should -Invoke Get-Tenants -Times 0
        }
    }

    Context 'a value that does not match its declared type falls back to the quoted form' {
        BeforeEach {
            $script:GlobalRows = @(
                New-VariableRow -Name 'badint' -Value 'not-a-number' -VariableType 'integer'
                New-VariableRow -Name 'badbool' -Value 'maybe' -VariableType 'boolean'
                New-VariableRow -Name 'badjson' -Value '{not json' -VariableType 'json'
            )
        }

        It 'keeps the JSON valid rather than emitting a bare literal' {
            foreach ($Name in @('badint', 'badbool', 'badjson')) {
                # Braces doubled: -f treats a single brace as a format placeholder.
                $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text ('{{"v":"%{0}%"}}' -f $Name) -EscapeForJson
                (Test-IsValidJson $Result) | Should -BeTrue -Because "$Name should degrade to a quoted string"
                ($Result | ConvertFrom-Json).v | Should -BeOfType [string]
            }
        }
    }

    Context 'variables that predate typing are unaffected' {
        BeforeEach {
            # No VariableType property at all, and a value containing backslashes - the canonical
            # custom variable, per this function's own doc comment.
            $script:GlobalRows = @(
                New-VariableRow -Name 'wallpaperpath' -Value 'C:\Wallpapers\corp.png'
                New-VariableRow -Name 'sitecode' -Value 'FAB01'
            )
        }

        It 'escapes an untyped variable only when the caller asks for it' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%wallpaperpath%"}' -EscapeForJson |
                Should -Be '{"v":"C:\\Wallpapers\\corp.png"}'

            # Unescaped is the pre-existing behaviour of the callers that do not pass the switch. It
            # produces invalid JSON, and this test pins that it is unchanged rather than endorsing it.
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%wallpaperpath%"}' |
                Should -Be '{"v":"C:\Wallpapers\corp.png"}'
        }

        It 'never unquotes an untyped variable' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%sitecode%"}' -EscapeForJson |
                Should -Be '{"v":"FAB01"}'
        }

        It 'substitutes into plain text unchanged' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'Copy from %wallpaperpath% now' |
                Should -Be 'Copy from C:\Wallpapers\corp.png now'
        }
    }

    Context 'a variable typed as string behaves exactly like an untyped one' {
        It 'produces identical output either way' {
            $script:GlobalRows = @(New-VariableRow -Name 'sitename' -Value 'Contoso "HQ"' -VariableType 'string')
            $Typed = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%sitename%"}' -EscapeForJson

            $script:GlobalRows = @(New-VariableRow -Name 'sitename' -Value 'Contoso "HQ"')
            $Untyped = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%sitename%"}' -EscapeForJson

            $Typed | Should -Be $Untyped
            (Test-IsValidJson $Typed) | Should -BeTrue
        }
    }

    Context 'scope and precedence' {
        It 'lets a tenant variable override a global one, type included' {
            $script:GlobalRows = @(New-VariableRow -Name 'timeout' -Value 'global-value')
            $script:TenantRows = @(New-VariableRow -Name 'timeout' -Value '900' -VariableType 'integer')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%timeout%"}' -EscapeForJson |
                Should -Be '{"v":900}'
        }

        It 'lets a tenant group variable override a global one' {
            $script:GlobalRows = @(New-VariableRow -Name 'onedrive' -Value 'block')
            $script:GroupVariables = @{ onedrive = @{ Value = 'allow'; VariableType = 'string'; Groups = @('Allow OneDrive'); Conflict = $false } }

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%onedrive%' | Should -Be 'allow'
        }

        It 'lets a tenant variable override a tenant group one' {
            $script:GroupVariables = @{ onedrive = @{ Value = 'allow'; VariableType = 'string'; Groups = @('Allow OneDrive'); Conflict = $false } }
            $script:TenantRows = @(New-VariableRow -Name 'onedrive' -Value 'tenant')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%onedrive%' | Should -Be 'tenant'
        }

        It 'adds a joining tenant group and tenant list to the inherited list, without duplicates' {
            $script:GlobalRows = @(New-VariableRow -Name 'ranges' -Value '["10.0.0.0/8","192.168.0.0/16"]' -VariableType 'list')
            $script:GroupVariables = @{ ranges = @{ Value = '["172.16.0.0/12"]'; VariableType = 'list'; JoinInherited = $true; Groups = @('Branches'); Conflict = $false } }
            $Row = New-VariableRow -Name 'ranges' -Value '["10.0.0.0/8","203.0.113.0/24"]' -VariableType 'list'
            $Row | Add-Member -NotePropertyName 'JoinInherited' -NotePropertyValue $true
            $script:TenantRows = @($Row)

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%ranges%"}' -EscapeForJson |
                Should -Be '{"v":["10.0.0.0/8","192.168.0.0/16","172.16.0.0/12","203.0.113.0/24"]}'
        }

        It 'replaces the inherited list when the variable does not join' {
            $script:GlobalRows = @(New-VariableRow -Name 'ranges' -Value '["10.0.0.0/8"]' -VariableType 'list')
            $script:TenantRows = @(New-VariableRow -Name 'ranges' -Value '["203.0.113.0/24"]' -VariableType 'list')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%ranges%"}' -EscapeForJson |
                Should -Be '{"v":["203.0.113.0/24"]}'
        }

        It 'replaces an inherited value that is not a list even when joining' {
            $script:GlobalRows = @(New-VariableRow -Name 'ranges' -Value '10.0.0.0/8')
            $Row = New-VariableRow -Name 'ranges' -Value '["203.0.113.0/24"]' -VariableType 'list'
            $Row | Add-Member -NotePropertyName 'JoinInherited' -NotePropertyValue $true
            $script:TenantRows = @($Row)

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%ranges%"}' -EscapeForJson |
                Should -Be '{"v":["203.0.113.0/24"]}'
        }

        It 'previews a joining tenant list over the inherited value, not its own saved one' {
            $script:GlobalRows = @(New-VariableRow -Name 'ranges' -Value '["10.0.0.0/8"]' -VariableType 'list')
            $Row = New-VariableRow -Name 'ranges' -Value '["198.51.100.0/24"]' -VariableType 'list'
            $Row | Add-Member -NotePropertyName 'JoinInherited' -NotePropertyValue $true
            $script:TenantRows = @($Row)
            $Preview = @{ Name = 'ranges'; Value = '["203.0.113.0/24"]'; VariableType = 'list'; JoinInherited = $true }

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%ranges%"}' -EscapeForJson -PreviewVariable $Preview |
                Should -Be '{"v":["10.0.0.0/8","203.0.113.0/24"]}'
        }

        It 'keeps the global value and warns when tenant groups disagree' {
            Mock -CommandName Write-LogMessage
            $script:GlobalRows = @(New-VariableRow -Name 'aiblock' -Value 'global')
            $script:GroupVariables = @{ aiblock = @{ Value = 'a'; VariableType = 'string'; Groups = @('One', 'Two'); Conflict = $true } }

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%aiblock%' | Should -Be 'global'
            Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -match '%aiblock%.*One, Two' }
        }

        It 'does not warn about a conflict the tenant has overridden or the text does not use' {
            Mock -CommandName Write-LogMessage
            $script:GroupVariables = @{
                aiblock = @{ Value = 'a'; VariableType = 'string'; Groups = @('One', 'Two'); Conflict = $true }
                unused  = @{ Value = 'a'; VariableType = 'string'; Groups = @('One', 'Two'); Conflict = $true }
            }
            $script:TenantRows = @(New-VariableRow -Name 'aiblock' -Value 'tenant')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%aiblock%' | Should -Be 'tenant'
            Should -Invoke Write-LogMessage -Times 0 -Exactly
        }

        It 'reads the variables once per tenant for repeated substitutions' {
            Mock -CommandName Get-CIPPTenantGroupVariables -MockWith { @{} }
            $script:GlobalRows = @(New-VariableRow -Name 'site' -Value 'HQ')

            1..3 | ForEach-Object { Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%site%' | Should -Be 'HQ' }

            Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly
            Should -Invoke Get-CIPPTenantGroupVariables -Times 1 -Exactly
        }

        It 'reads a changed variable once the memo expires' {
            Mock -CommandName Get-CIPPTenantGroupVariables -MockWith { @{} }
            $script:GlobalRows = @(New-VariableRow -Name 'site' -Value 'HQ')
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%site%' | Should -Be 'HQ'

            $script:GlobalRows = @(New-VariableRow -Name 'site' -Value 'Branch')
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%site%' | Should -Be 'HQ'
            $script:CIPPVariableMemo.Expires = [datetime]::UtcNow.AddSeconds(-1)
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%site%' | Should -Be 'Branch'
        }

        It 'keeps each tenant to its own variables' {
            $script:TenantRows = @(New-VariableRow -Name 'site' -Value 'Contoso HQ')
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%site%' | Should -Be 'Contoso HQ'

            Mock -CommandName Get-Tenants -MockWith { [pscustomobject]@{ customerId = '22222222-2222-2222-2222-222222222222'; defaultDomainName = 'fabrikam.onmicrosoft.com' } }
            $script:TenantRows = @(New-VariableRow -Name 'site' -Value 'Fabrikam HQ')
            Get-CIPPTextReplacement -TenantFilter 'fabrikam.onmicrosoft.com' -Text '%site%' | Should -Be 'Fabrikam HQ'
        }

        It 'still replaces reserved variables' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'Welcome to %tenantname% (%tenantid%)' |
                Should -Be 'Welcome to Contoso Ltd (11111111-1111-1111-1111-111111111111)'
        }

        It 'resolves the initial domain prefix without its onmicrosoft suffix' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'mail+%initialdomainprefix%@example.com (%initialdomain%)' |
                Should -Be 'mail+contoso@example.com (contoso.onmicrosoft.com)'
        }

        It 'returns non-string input untouched' {
            $Input = @{ a = 1 }
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Input | Should -Be $Input
        }

        It 'returns the text unchanged when there is no tenant context' {
            Get-CIPPTextReplacement -TenantFilter '' -Text 'Nothing %lockseconds% replaced' |
                Should -Be 'Nothing %lockseconds% replaced'
        }
    }

    Context 'built-in tokens honour -EscapeForJson' {
        BeforeEach {
            # A tenant display name is free text an operator typed into Partner Center. CIPP does not
            # control it, so it has to be escaped exactly like a custom variable is.
            Mock -CommandName Get-Tenants -MockWith {
                [pscustomobject]@{
                    customerId        = '11111111-1111-1111-1111-111111111111'
                    defaultDomainName = 'contoso.onmicrosoft.com'
                    initialDomainName = 'contoso.onmicrosoft.com'
                    displayName       = 'Contoso "HQ" \ Ltd'
                }
            }
        }

        It 'escapes a display name containing a quote and a backslash' {
            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%tenantname%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            ($Result | ConvertFrom-Json).v | Should -Be 'Contoso "HQ" \ Ltd'
        }

        It 'survives the round trip a caller performs on a whole document' {
            # This is Push-CIPPStandard's pattern: serialize, replace, reparse.
            $Document = [pscustomobject]@{ displayName = '%tenantname%'; domain = '%tenantfilter%' } | ConvertTo-Json -Compress
            $Replaced = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Document -EscapeForJson

            { $Replaced | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw
            ($Replaced | ConvertFrom-Json).displayName | Should -Be 'Contoso "HQ" \ Ltd'
        }

        It 'leaves a built-in token unescaped when the caller does not ask' {
            # Pinning the pre-existing behaviour of the callers that pass plain text, not JSON.
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'Welcome to %tenantname%' |
                Should -Be 'Welcome to Contoso "HQ" \ Ltd'
        }
    }

    Context 'replacement values are written literally' {
        It 'does not expand a regex substitution pattern in a custom variable' {
            # -replace reads its replacement as a substitution pattern, so an unescaped $& would be
            # replaced by the matched token rather than written out.
            $script:GlobalRows = @(New-VariableRow -Name 'adminpw' -Value 'P@ss$&word$1$$')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'pw=%adminpw%' |
                Should -Be 'pw=P@ss$&word$1$$'
        }

        It 'does not expand a regex substitution pattern in a built-in token' {
            Mock -CommandName Get-Tenants -MockWith {
                [pscustomobject]@{
                    customerId        = '11111111-1111-1111-1111-111111111111'
                    defaultDomainName = 'contoso.onmicrosoft.com'
                    initialDomainName = 'contoso.onmicrosoft.com'
                    displayName       = 'Smith $& Sons'
                }
            }

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'Welcome to %tenantname%' |
                Should -Be 'Welcome to Smith $& Sons'
        }

        It 'keeps a dollar sign intact through JSON escaping' {
            $script:GlobalRows = @(New-VariableRow -Name 'sharepath' -Value '\\srv\share$\folder')

            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%sharepath%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            ($Result | ConvertFrom-Json).v | Should -Be '\\srv\share$\folder'
        }

        It 'does not expand a substitution pattern inside a json typed variable' {
            $script:GlobalRows = @(New-VariableRow -Name 'paths' -Value '["c:\\a$&b"]' -VariableType 'json')

            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%paths%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            @(($Result | ConvertFrom-Json).v) | Should -Be @('c:\a$&b')
        }
    }

    Context 'variable names are matched literally' {
        It 'does not treat a regex metacharacter in a name as a pattern' {
            $script:GlobalRows = @(New-VariableRow -Name 'app.exe' -Value 'winword.exe')

            # %appXexe% would match too if the name were used as a raw regex.
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%app.exe% and %appXexe%' |
                Should -Be 'winword.exe and %appXexe%'
        }

        It 'still replaces a name containing brackets' {
            $script:GlobalRows = @(New-VariableRow -Name 'drive[main]' -Value 'D:')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'path=%drive[main]%\data' |
                Should -Be 'path=D:\data'
        }
    }

    Context 'the Intune template regression' {
        BeforeEach {
            # A logon banner reading 'property of "Contoso"'. Spliced in unescaped it closes the
            # string it lands in, which is what produced: unexpected character was encountered: O.
            $script:GlobalRows = @(
                New-VariableRow -Name 'endpointdisclaimertitle' -Value 'Authorised Use Only'
                New-VariableRow -Name 'endpointdisclaimermessagel1' -Value 'This system is the property of "Onelife Dermatology HB".'
            )
        }

        It 'keeps a policy payload parseable when a banner variable contains a quote' {
            # Set-CIPPIntunePolicy and Invoke-CIPPStandardIntuneTemplate both call this on RAWJson
            # directly, so the variable lands one level deep. That is the level -EscapeForJson is for.
            $RawJson = '{"settings":[{"value":"%endpointdisclaimertitle%"},{"value":"%endpointdisclaimermessagel1%"}]}'

            $Replaced = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $RawJson -EscapeForJson

            { $Replaced | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw
            @(($Replaced | ConvertFrom-Json).settings.value)[1] |
                Should -Be 'This system is the property of "Onelife Dermatology HB".'
        }

        It 'produces the documented failure without the switch' {
            $RawJson = '{"settings":[{"value":"%endpointdisclaimermessagel1%"}]}'

            $Replaced = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $RawJson

            (Test-IsValidJson $Replaced) | Should -BeFalse -Because 'this is the bug the switch exists to prevent'
        }

        It 'escapes for one level of nesting only' {
            # Pins a real limit rather than a wish: a value is escaped for the document it is spliced
            # into, so a JSON document carried as a string inside that document needs a second pass
            # this function does not make. That is why Push-CIPPStandard drops the template picker's
            # rawData snapshot instead of trying to escape its way through it - see
            # Remove-CIPPStandardSettingsRawData.
            $Nested = [pscustomobject]@{
                RAWJson = '{"settings":[{"value":"%endpointdisclaimermessagel1%"}]}'
            } | ConvertTo-Json -Compress

            $Replaced = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Nested -EscapeForJson

            # The outer document survives - the reparse Push-CIPPStandard performs no longer throws.
            { $Replaced | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw
            # The inner one does not, which is why it must never reach this function nested.
            (Test-IsValidJson ($Replaced | ConvertFrom-Json).RAWJson) | Should -BeFalse
        }
    }

    Context 'reserved variables cannot be shadowed' {
        It 'leaves a Windows device token for the device to expand' {
            # An Intune template ships %SystemRoot% expecting Windows to resolve it on the endpoint.
            # A custom variable of the same name must not intercept it.
            $script:GlobalRows = @(New-VariableRow -Name 'systemroot' -Value 'C:\Hijacked')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'path=%SystemRoot%\system32' |
                Should -Be 'path=%SystemRoot%\system32'
        }

        It 'applies the guard regardless of the case the variable was saved under' {
            $script:GlobalRows = @(New-VariableRow -Name 'SystemRoot' -Value 'C:\Hijacked')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'path=%SystemRoot%\system32' |
                Should -Be 'path=%SystemRoot%\system32'
        }

        It 'protects every device token an Intune payload relies on' {
            $DeviceTokens = @(
                'serial', 'systemdrive', 'system32', 'osdrive', 'temp',
                'userprofile', 'username', 'userdomain', 'windir',
                'programfiles', 'programfiles(x86)', 'programdata'
            )
            foreach ($Token in $DeviceTokens) {
                $script:GlobalRows = @(New-VariableRow -Name $Token -Value 'HIJACKED')
                $Text = "value=%$Token%"

                Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Text |
                    Should -Be $Text -Because "%$Token% is reserved for the device"
            }
        }

        It 'still resolves a tenant token the guard lists' {
            # The guard stops a custom variable shadowing it; the built-in pass still fills it in.
            $script:GlobalRows = @(New-VariableRow -Name 'tenantname' -Value 'Shadowed')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'Welcome to %tenantname%' |
                Should -Be 'Welcome to Contoso Ltd'
        }
    }

    Context 'lazily resolved tokens' {
        BeforeEach {
            $script:ConfigRow = [pscustomobject]@{ Value = 'https://cipp.contoso.com' }
            Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
                param($Filter)
                if ($Filter -match 'InstanceProperties') { return $script:ConfigRow }
                Get-MockVariableRows -Filter $Filter
            }
            Mock -CommandName Get-CIPPSchemaExtensions -MockWith {
                @(
                    [pscustomobject]@{ id = 'extABC_otherThing' }
                    [pscustomobject]@{ id = 'extABC_cippUser' }
                )
            }
        }

        It 'resolves %cippurl% from the Config table' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'Open %cippurl%/standards' |
                Should -Be 'Open https://cipp.contoso.com/standards'
        }

        It 'leaves %cippurl% alone when the instance has no URL recorded' {
            $script:ConfigRow = $null

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'Open %cippurl%' |
                Should -Be 'Open %cippurl%'
        }

        It 'resolves %cippuserschema% to the cippUser extension' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'schema=%cippuserschema%' |
                Should -Be 'schema=extABC_cippUser'
        }

        It 'does not look the schema up when the token is absent' {
            # The lookup is a Graph call, so it must stay behind the guard.
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'nothing to do here' | Out-Null

            Should -Invoke Get-CIPPSchemaExtensions -Times 0 -Exactly
        }

        It 'escapes a lazily resolved token for JSON as well' {
            $script:ConfigRow = [pscustomobject]@{ Value = 'https://cipp.contoso.com/a"b' }

            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%cippurl%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            ($Result | ConvertFrom-Json).v | Should -Be 'https://cipp.contoso.com/a"b'
        }
    }

    Context 'partner tokens' {
        BeforeEach {
            $script:OldTenantId = $env:TenantID
            $script:OldAppId = $env:ApplicationID
            $env:TenantID = 'partner-tenant-guid'
            $env:ApplicationID = 'sam-app-guid'
        }
        AfterEach {
            $env:TenantID = $script:OldTenantId
            $env:ApplicationID = $script:OldAppId
        }

        It 'resolves the partner tenant and SAM application ids' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%partnertenantid%/%samappid%' |
                Should -Be 'partner-tenant-guid/sam-app-guid'
        }
    }

    Context 'the partner tenant addressed by ID' {
        # Resolving the partner/home tenant by its GUID used to skip Get-Tenants entirely, so only
        # global variables resolved and built-in tokens came out empty - passing the domain worked,
        # passing the ID silently did not (issue #356, diagnosis note).
        BeforeEach {
            $script:OldTenantId = $env:TenantID
            $env:TenantID = '99999999-9999-9999-9999-999999999999'
            Mock -CommandName Get-Tenants -MockWith {
                [pscustomobject]@{
                    customerId        = '99999999-9999-9999-9999-999999999999'
                    defaultDomainName = 'partner.onmicrosoft.com'
                    initialDomainName = 'partner.onmicrosoft.com'
                    displayName       = '*Partner Tenant'
                }
            }
        }
        AfterEach {
            $env:TenantID = $script:OldTenantId
        }

        It 'resolves per-tenant variables' {
            $script:TenantRows = @(New-VariableRow -Name 'sitecode' -Value 'HQ01')

            Get-CIPPTextReplacement -TenantFilter $env:TenantID -Text 'site=%sitecode%' |
                Should -Be 'site=HQ01'
        }

        It 'resolves built-in tenant tokens' {
            Get-CIPPTextReplacement -TenantFilter $env:TenantID -Text '%tenantname% (%tenantfilter%)' |
                Should -Be '*Partner Tenant (partner.onmicrosoft.com)'
        }

        It 'degrades to globals only when the partner tenant is not in the tenant cache' {
            # Own-tenant mode off and the partner tenant unmanaged: Get-Tenants finds nothing, and
            # deliberately does not trigger a cache rebuild for the partner GUID. Behaviour is then
            # what it was before the fix - global variables only, built-in tokens empty.
            Mock -CommandName Get-Tenants -MockWith { $null }
            $script:TenantRows = @(New-VariableRow -Name 'sitecode' -Value 'HQ01')

            Get-CIPPTextReplacement -TenantFilter $env:TenantID -Text 'site=%sitecode% id=[%tenantid%]' |
                Should -Be 'site=%sitecode% id=[]'
        }
    }

    Context 'tenant scoping' {
        It 'falls back to the defaultDomainName partition when the customerId partition is empty' {
            # Rows written before the customerId convention are keyed on the domain name.
            Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
                param($Filter)
                if ($Filter -match "PartitionKey eq 'contoso.onmicrosoft.com'") {
                    return @([pscustomobject]@{ PartitionKey = 'contoso.onmicrosoft.com'; RowKey = 'sitecode'; Value = 'LEGACY01' })
                }
                return @()
            }

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'site=%sitecode%' |
                Should -Be 'site=LEGACY01'
        }

        It 'resolves built-in tokens to empty when the tenant cannot be found' {
            Mock -CommandName Get-Tenants -MockWith { $null }

            Get-CIPPTextReplacement -TenantFilter 'ghost.onmicrosoft.com' -Text 'id=[%tenantid%]' |
                Should -Be 'id=[]'
        }
    }

    Context 'rows the table may hold' {
        It 'skips a row with no Value column instead of failing' {
            $script:GlobalRows = @(
                New-ValuelessRow -Name 'broken'
                New-VariableRow -Name 'sitecode' -Value 'FAB01'
            )

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%broken%/%sitecode%' |
                Should -Be '%broken%/FAB01'
        }

        It 'substitutes an empty value as empty' {
            $script:GlobalRows = @(New-VariableRow -Name 'suffix' -Value '')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'name%suffix%end' |
                Should -Be 'nameend'
        }
    }

    Context 'awkward values survive JSON escaping' {
        It 'escapes newlines and tabs' {
            $Banner = "Line one`r`nLine two`tTabbed"
            $script:GlobalRows = @(New-VariableRow -Name 'banner' -Value $Banner)

            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%banner%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            ($Result | ConvertFrom-Json).v | Should -Be $Banner
        }

        It 'round-trips non-ASCII text' {
            $Value = 'Ærø - naive - 日本語 - emoji'
            $script:GlobalRows = @(New-VariableRow -Name 'sitename' -Value $Value)

            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%sitename%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            ($Result | ConvertFrom-Json).v | Should -Be $Value
        }

        It 'escapes a value that is itself a JSON document' {
            # An untyped variable holding JSON is still a string, so it has to be escaped as one.
            $script:GlobalRows = @(New-VariableRow -Name 'blob' -Value '{"a":1,"b":"two"}')

            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%blob%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            ($Result | ConvertFrom-Json).v | Should -Be '{"a":1,"b":"two"}'
        }

        It 'handles every awkward character at once' {
            $Value = "quote "" backslash \ tab`t newline`n dollar `$& brace `${x}"
            $script:GlobalRows = @(New-VariableRow -Name 'kitchen' -Value $Value)

            $Result = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%kitchen%"}' -EscapeForJson

            (Test-IsValidJson $Result) | Should -BeTrue
            ($Result | ConvertFrom-Json).v | Should -Be $Value
        }
    }

    Context 'multiple tokens in one document' {
        BeforeEach {
            $script:GlobalRows = @(
                New-VariableRow -Name 'sitecode' -Value 'FAB01'
                New-VariableRow -Name 'drive' -Value 'D:'
            )
        }

        It 'replaces every occurrence of the same token' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%sitecode%-%sitecode%-%sitecode%' |
                Should -Be 'FAB01-FAB01-FAB01'
        }

        It 'replaces adjacent tokens' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%drive%%sitecode%' |
                Should -Be 'D:FAB01'
        }

        It 'mixes custom and built-in tokens' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%sitecode%@%tenantfilter%' |
                Should -Be 'FAB01@contoso.onmicrosoft.com'
        }

        It 'matches a token whatever case the template used' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text 'site=%SiteCode%' |
                Should -Be 'site=FAB01'
        }
    }

    Context 'nested custom variables' {
        It 'resolves a variable that references another, whatever order they enumerate in' {
            # Six pairs: one pass in hashtable order leaves some inner token unresolved almost every run.
            $script:GlobalRows = @(foreach ($N in 1..6) {
                    New-VariableRow -Name "outer$N" -Value "%inner$N%-$N"
                    New-VariableRow -Name "inner$N" -Value "in$N"
                })
            $Text = (1..6 | ForEach-Object { "%outer$_%" }) -join ','

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Text |
                Should -Be ((1..6 | ForEach-Object { "in$_-$_" }) -join ',')
        }

        It 'resolves a built-in token inside a custom variable' {
            $script:GlobalRows = @(New-VariableRow -Name 'breakglass' -Value 'bg1@%initialdomain%')
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%breakglass%' | Should -Be 'bg1@contoso.onmicrosoft.com'
        }

        It 'stops after two levels so a self-referencing variable cannot loop' {
            $script:GlobalRows = @(New-VariableRow -Name 'loop' -Value 'x%loop%')
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%loop%' | Should -Be 'xx%loop%'
        }
    }

    Context 'text without a token' {
        It 'is returned unchanged without reading tenants or variables' {
            $script:GlobalRows = @(New-VariableRow -Name 'sitename' -Value 'Contoso')
            $Text = '{"requests":[{"id":"1","body":{"Identity":"user@contoso.com"}}]}'

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Text -EscapeForJson | Should -BeExactly $Text
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '' | Should -BeExactly ''
            Should -Invoke Get-Tenants -Times 0 -Exactly
            Should -Invoke Get-CIPPAzDataTableEntity -Times 0 -Exactly
        }
    }

    Context 'repeated resolution' {
        It 'is stable when the pipeline resolves the same text twice' {
            # Push-CIPPStandard resolves the settings, then the standard resolves its payload again.
            $script:GlobalRows = @(New-VariableRow -Name 'sitename' -Value 'Contoso "HQ"')

            $Once = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"v":"%sitename%"}' -EscapeForJson
            $Twice = Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text $Once -EscapeForJson

            $Twice | Should -Be $Once
            ($Twice | ConvertFrom-Json).v | Should -Be 'Contoso "HQ"'
        }
    }

    Context 'directory role SIDs' {
        BeforeEach {
            $script:CachedRoles = @(
                [pscustomobject]@{ id = '213b2724-13c2-4b72-b093-955d2e9f7320'; roleTemplateId = '62e90394-69f5-4237-9190-012177145e10' }
            )
            Mock -CommandName New-CIPPDbRequest -MockWith { $script:CachedRoles }
        }

        It 'resolves the role SID from the cached directoryRole object id' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '{"sid":"%globaladminsid%"}' -EscapeForJson |
                Should -Be '{"sid":"S-1-12-1-557524772-1265767362-1570083760-544448302"}'
            Should -Invoke New-CIPPDbRequest -Times 1 -Exactly -ParameterFilter { $Type -eq 'Roles' }
        }

        It 'throws instead of substituting an empty value when the role is not cached' {
            { Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%deviceadminsid%' } |
                Should -Throw '*%deviceadminsid%*'
        }

        It 'ignores a custom variable with the same name' {
            $script:GlobalRows = @(New-VariableRow -Name 'globaladminsid' -Value 'S-1-12-1-1-2-3-4')

            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%globaladminsid%' |
                Should -Be 'S-1-12-1-557524772-1265767362-1570083760-544448302'
        }

        It 'does not read the cache when no role SID token is used' {
            Get-CIPPTextReplacement -TenantFilter 'contoso.onmicrosoft.com' -Text '%tenantname%' | Should -Be 'Contoso Ltd'
            Should -Invoke New-CIPPDbRequest -Times 0 -Exactly
        }
    }
}
