# GHSA-w39h-8vjv-6qm5: a curly quote in a dynamic group rule value must stay data once the string is compiled.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/ConvertTo-CIPPScriptBlockValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/TenantGroups/Test-CIPPDynamicGroupFilter.ps1')

    function New-Tenant {
        param($Id, $Env, $Status = 'granularDelegatedAdminPrivileges')
        [pscustomobject]@{
            customerId               = $Id
            delegatedPrivilegeStatus = $Status
            customVariables          = @{ Env = [pscustomobject]@{ Value = $Env } }
        }
    }

    function Invoke-Rule {
        param($Rule, $Tenants)
        $String = Test-CIPPDynamicGroupFilter -Rule $Rule -WarningAction SilentlyContinue
        if ($null -eq $String) { return $null }
        , @(@($Tenants) | Where-Object ([ScriptBlock]::Create($String)))
    }
}

Describe 'Test-CIPPDynamicGroupFilter' {
    It 'keeps a <Name> quote in a custom variable value inside the literal' -ForEach @(
        @{ Name = 'ASCII'; Quote = [char]0x27 }
        @{ Name = 'U+2018'; Quote = [char]0x2018 }
        @{ Name = 'U+2019'; Quote = [char]0x2019 }
        @{ Name = 'U+201A'; Quote = [char]0x201A }
        @{ Name = 'U+201B'; Quote = [char]0x201B }
    ) {
        $Payload = "a$Quote -or 1 -eq 1 -or ${Quote}b"
        $Rule = [pscustomobject]@{ property = 'customVariable'; operator = 'eq'; value = [pscustomobject]@{ variableName = 'Env'; value = $Payload } }
        $Tenants = @((New-Tenant -Id 'c1' -Env 'prod'), (New-Tenant -Id 'c2' -Env $Payload))

        $Hits = Invoke-Rule -Rule $Rule -Tenants $Tenants

        $Hits.customerId | Should -Be @('c2')
    }

    It 'keeps a curly quote in a delegated access status value inside the literal' {
        $Payload = "a$([char]0x2019) -or 1 -eq 1 -or $([char]0x2019)b"
        $Rule = [pscustomobject]@{ property = 'delegatedAccessStatus'; operator = 'eq'; value = [pscustomobject]@{ value = $Payload } }
        $Tenants = @((New-Tenant -Id 'c1'), (New-Tenant -Id 'c2' -Status $Payload))

        $Hits = Invoke-Rule -Rule $Rule -Tenants $Tenants

        $Hits.customerId | Should -Be @('c2')
    }

    It 'still refuses values with denylisted characters' {
        $Rule = [pscustomobject]@{ property = 'customVariable'; operator = 'eq'; value = [pscustomobject]@{ variableName = 'Env'; value = 'a$(1)' } }
        Test-CIPPDynamicGroupFilter -Rule $Rule -WarningAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'matches a plain value with an apostrophe' {
        $Rule = [pscustomobject]@{ property = 'customVariable'; operator = 'like'; value = [pscustomobject]@{ variableName = 'Env'; value = "O'Brien" } }
        $Tenants = @((New-Tenant -Id 'c1' -Env "O'Brien Ltd"), (New-Tenant -Id 'c2' -Env 'Other'))

        (Invoke-Rule -Rule $Rule -Tenants $Tenants).customerId | Should -Be @('c1')
    }

    It 'mailProvider <Operator> matches on the provider name' -ForEach @(
        @{ Operator = 'eq'; Expected = @('c1') }
        @{ Operator = 'ne'; Expected = @('c2', 'c3') }
    ) {
        $Rule = [pscustomobject]@{ property = 'mailProvider'; operator = $Operator; value = [pscustomobject]@{ value = 'Barracuda Email Gateway Defense' } }
        $Tenants = @(
            [pscustomobject]@{ customerId = 'c1'; mailProvider = 'Barracuda Email Gateway Defense' }
            [pscustomobject]@{ customerId = 'c2'; mailProvider = 'Microsoft 365' }
            [pscustomobject]@{ customerId = 'c3'; mailProvider = 'Unknown' }
        )

        (Invoke-Rule -Rule $Rule -Tenants $Tenants).customerId | Should -Be $Expected
    }

    It 'refuses a mailProvider <Case>' -ForEach @(
        @{ Case = 'injection value'; Operator = 'eq'; Value = 'x$(1)' }
        @{ Case = 'semicolon value'; Operator = 'eq'; Value = 'x; Get-Process' }
        @{ Case = 'empty value'; Operator = 'eq'; Value = '' }
        @{ Case = 'unsupported operator'; Operator = 'like'; Value = 'Google' }
    ) {
        $Rule = [pscustomobject]@{ property = 'mailProvider'; operator = $Operator; value = [pscustomobject]@{ value = $Value } }
        Test-CIPPDynamicGroupFilter -Rule $Rule -WarningAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'keeps a curly quote in a mailProvider value inside the literal' {
        $Payload = "a$([char]0x2019) -or 1 -eq 1 -or $([char]0x2019)b"
        $Rule = [pscustomobject]@{ property = 'mailProvider'; operator = 'eq'; value = [pscustomobject]@{ value = $Payload } }
        $Tenants = @([pscustomobject]@{ customerId = 'c1'; mailProvider = 'Google' }, [pscustomobject]@{ customerId = 'c2'; mailProvider = $Payload })

        (Invoke-Rule -Rule $Rule -Tenants $Tenants).customerId | Should -Be @('c2')
    }

    It 'accepts every rule property the tenant groups API will save' {
        # The API validates rules on save; a property allowed there but not here (or the reverse) breaks the group
        $Pattern = "AllowedDynamicProperties = @\((.+?)\)"
        $ApiPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ExecTenantGroup.ps1'
        $FilterPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/TenantGroups/Test-CIPPDynamicGroupFilter.ps1'
        $ApiList = [regex]::Match((Get-Content $ApiPath -Raw), $Pattern).Groups[1].Value
        $FilterList = [regex]::Match((Get-Content $FilterPath -Raw), $Pattern.Replace('Dynamic', '')).Groups[1].Value
        $ApiList | Should -Not -BeNullOrEmpty
        $ApiList | Should -Be $FilterList
    }
}
