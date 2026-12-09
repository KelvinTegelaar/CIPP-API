# Pester tests for Get-CIPPMSPAppInstallCommand and ConvertTo-CIPPSafePwshArg escaping

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $env:CIPPRootPath = $RepoRoot

    function Get-CIPPTextReplacement { param($TenantFilter, $Text) $Text }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/ConvertTo-CIPPScriptBlockValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPSafePwshArg.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPMSPAppInstallCommand.ps1')

    $script:Tenant = [PSCustomObject]@{ customerId = 'cust-1'; defaultDomainName = 'contoso.onmicrosoft.com' }

    # Parse generated PowerShell and return its first statement, failing on any parse error.
    function Get-FirstStatement {
        param([string]$Script)
        $Tokens = $null; $Errors = $null
        $Ast = [System.Management.Automation.Language.Parser]::ParseInput($Script, [ref]$Tokens, [ref]$Errors)
        $Errors | Should -BeNullOrEmpty
        , @($Ast.EndBlock.Statements)
    }
}

Describe 'Hostile values stay data in generated PowerShell' {
    BeforeDiscovery {
        $Hostile = @(
            @{ Name = 'single quote'; Value = "evil.example'; Set-Content x y; #" }
            @{ Name = 'left typographic quote'; Value = "evil.example$([char]0x2018); Set-Content x y; #" }
            @{ Name = 'right typographic quote'; Value = "evil.example$([char]0x2019); Set-Content x y; #" }
            @{ Name = 'low-9 quote'; Value = "evil.example$([char]0x201A); Set-Content x y; #" }
            @{ Name = 'reversed-9 quote'; Value = "evil.example$([char]0x201B); Set-Content x y; #" }
            @{ Name = 'subexpression'; Value = 'evil.example$(Set-Content x y)' }
            @{ Name = 'backtick and semicolon'; Value = 'evil.example`; Set-Content x y' }
            @{ Name = 'double quote'; Value = 'evil.example"; Set-Content x y; #' }
            @{ Name = 'regex replacement token'; Value = 'evil.example$&$1' }
        )
    }

    It 'Automate detection script keeps a <Name> value inside the server literal' -ForEach $Hostile {
        $Result = Get-CIPPMSPAppInstallCommand -RmmName 'automate' -Tenant $script:Tenant -Params @{ Server = $Value; InstallerToken = 't'; LocationID = '1' }
        $Statements = Get-FirstStatement -Script $Result.DetectionScriptContent
        $First = $Statements[0]
        $First | Should -BeOfType ([System.Management.Automation.Language.AssignmentStatementAst])
        $Literal = $First.Right.Expression
        $Literal | Should -BeOfType ([System.Management.Automation.Language.StringConstantExpressionAst])
        $Literal.Value | Should -BeExactly $Value
        ($Statements | Where-Object { $_.Extent.Text -like 'Set-Content*' }) | Should -BeNullOrEmpty
    }

    It 'ConvertTo-CIPPSafePwshArg keeps a <Name> value as one argument' -ForEach $Hostile {
        $Statements = Get-FirstStatement -Script "install.ps1 -Server $(ConvertTo-CIPPSafePwshArg -Value $Value)"
        $Statements.Count | Should -Be 1
        $Elements = $Statements[0].PipelineElements[0].CommandElements
        $Elements.Count | Should -Be 3
        $Elements[2].Value | Should -BeExactly $Value
    }

    It 'ConvertTo-CIPPSafePwshArg strips line breaks' {
        ConvertTo-CIPPSafePwshArg -Value "a`r`nb" | Should -Not -Match "[`r`n]"
    }

    It 'a normal server name is unchanged' {
        $Result = Get-CIPPMSPAppInstallCommand -RmmName 'automate' -Tenant $script:Tenant -Params @{ Server = 'https://automate.contoso.com'; InstallerToken = 't'; LocationID = '1' }
        $Result.DetectionScriptContent | Should -Match ([regex]::Escape("`$ServerAddress = 'https://automate.contoso.com'"))
        $Result.InstallCommandLine | Should -Match ([regex]::Escape("-Server 'https://automate.contoso.com'"))
    }
}

Describe 'Values are resolved for the tenant before they are quoted' {
    It 'replaces a variable in the NCentral package name, then quotes it' {
        Mock Get-CIPPTextReplacement { $Text.Replace('%site%', "O'Brien") }
        $Result = Get-CIPPMSPAppInstallCommand -RmmName 'NCentral' -Tenant $script:Tenant -PackageName 'CUSTOMERNAME=%site%'
        $Result.InstallCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -InstallParam 'CUSTOMERNAME=O''Brien'"
    }

    It 'uses the value keyed for All Tenants when the tenant has none of its own, from <Name>' -ForEach @(
        @{ Name = 'a hashtable'; Token = @{ AllTenants = 'tok-all' } }
        @{ Name = 'an object'; Token = [pscustomobject]@{ AllTenants = 'tok-all' } }
    ) {
        $Result = Get-CIPPMSPAppInstallCommand -RmmName 'ninja' -Tenant $script:Tenant -Params @{ NinjaToken = $Token }
        $Result.InstallCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Token 'tok-all'"
    }

    It 'keeps the command lines of <RmmName> for ordinary values' -ForEach @(
        @{ RmmName = 'datto'; Params = @{ DattoURL = 'https://merlot.centrastage.net'; DattoGUID = @{ 'cust-1' = '0f8fad5b' } }; Install = "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -URL 'https://merlot.centrastage.net' -GUID '0f8fad5b'"; Uninstall = 'powershell.exe -ExecutionPolicy Bypass .\uninstall.ps1' }
        @{ RmmName = 'ninja'; Params = @{ NinjaToken = @{ 'cust-1' = 'plain-token-100' } }; Install = "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Token 'plain-token-100'"; Uninstall = 'powershell.exe -ExecutionPolicy Bypass .\uninstall.ps1' }
        @{ RmmName = 'huntress'; Params = @{ Orgkey = @{ 'cust-1' = 'north-office' }; AccountKey = 'abc123' }; Install = "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -OrgKey 'north-office' -acctkey 'abc123'"; Uninstall = 'powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Uninstall' }
        @{ RmmName = 'syncro'; Params = @{ ClientURL = @{ 'cust-1' = 'https://rmm.syncromsp.com/dl/msi/abc123' } }; Install = "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -URL 'https://rmm.syncromsp.com/dl/msi/abc123'"; Uninstall = 'powershell.exe -ExecutionPolicy Bypass .\uninstall.ps1' }
        @{ RmmName = 'NCentral'; Params = @{}; Install = "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -InstallParam 'ACTIVATIONKEY=abc CUSTOMERID=123'"; Uninstall = 'powershell.exe -ExecutionPolicy Bypass .\uninstall.ps1' }
        @{ RmmName = 'automate'; Params = @{ Server = 'https://automate.contoso.com'; InstallerToken = @{ 'cust-1' = 'tok 100%' }; LocationID = @{ 'cust-1' = '12' } }; Install = "c:\windows\sysnative\windowspowershell\v1.0\powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Server 'https://automate.contoso.com' -InstallerToken 'tok 100%' -LocationID '12'"; Uninstall = "c:\windows\sysnative\windowspowershell\v1.0\powershell.exe -ExecutionPolicy Bypass .\uninstall.ps1 -Server 'https://automate.contoso.com'" }
        @{ RmmName = 'cwcommand'; Params = @{ ClientURL = @{ 'cust-1' = 'https://prod.setup.itsupport247.net/setup' } }; Install = "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Url 'https://prod.setup.itsupport247.net/setup'"; Uninstall = 'powershell.exe -ExecutionPolicy Bypass .\uninstall.ps1' }
    ) {
        $Result = Get-CIPPMSPAppInstallCommand -RmmName $RmmName -Tenant $script:Tenant -Params $Params -PackageName 'ACTIVATIONKEY=abc CUSTOMERID=123'
        $Result.InstallCommandLine | Should -BeExactly $Install
        $Result.UninstallCommandLine | Should -BeExactly $Uninstall
    }
}
