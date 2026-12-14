# Pester tests for the Chocolatey install command New-CIPPIntuneAppDeployment builds from a template app.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:PreviousRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot

    function New-GraphGetRequest { [CmdletBinding()] param($uri, $tenantid) }
    function Write-LogMessage { [CmdletBinding()] param($message, $tenant, $API, $sev, $headers) }
    function Get-CIPPTextReplacement { [CmdletBinding()] param([string]$TenantFilter, $Text, [switch]$EscapeForJson) }
    function Add-CIPPPackagedApplication { [CmdletBinding()] param($AppBody, $TenantFilter, $FilePath, $FileName, $UnencryptedSize, $EncryptionInfo, $DisplayName, [switch]$KeepCommandLines) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/ConvertTo-CIPPScriptBlockValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPSafePwshArg.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/New-CIPPIntuneAppDeployment.ps1')

    function Get-ChocoInstallCommand {
        param([string]$SiteValue)
        Mock -CommandName Get-CIPPTextReplacement -MockWith { $Text.Replace('%site%', $SiteValue) }
        $AppConfig = [pscustomobject]@{
            type            = 'Choco'
            Applicationname = 'Git'
            PackageName     = 'git'
            CustomRepo      = 'https://repo.example/%site%'
            customArguments = '--params %site%'
        }
        $null = New-CIPPIntuneAppDeployment -AppConfig $AppConfig -TenantFilter 'contoso.onmicrosoft.com'
        $script:SentBody.installCommandLine
    }
}

AfterAll {
    $env:CIPPRootPath = $script:PreviousRootPath
}

Describe 'New-CIPPIntuneAppDeployment Chocolatey install command' {
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName New-GraphGetRequest -MockWith { @() }
        Mock -CommandName Add-CIPPPackagedApplication -MockWith { $script:SentBody = $AppBody; [pscustomobject]@{ id = 'app-0001' } }
    }

    It 'quotes a variable value that holds an apostrophe as one argument' {
        Get-ChocoInstallCommand -SiteValue "O'Brien" | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomRepo 'https://repo.example/O''Brien' -CustomArguments '--params O''Brien'"
    }

    It 'keeps the command for a variable value without an apostrophe' {
        Get-ChocoInstallCommand -SiteValue 'north' | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomRepo 'https://repo.example/north' -CustomArguments '--params north'"
    }

    It 'asks for the built command lines to be sent as they are' {
        $null = Get-ChocoInstallCommand -SiteValue 'north'
        Should -Invoke Add-CIPPPackagedApplication -Times 1 -Exactly -ParameterFilter { $KeepCommandLines }
    }

    It 'refuses a package name that holds a variable' {
        $AppConfig = [pscustomobject]@{ type = 'Choco'; Applicationname = 'Git'; PackageName = 'git%site%' }
        { New-CIPPIntuneAppDeployment -AppConfig $AppConfig -TenantFilter 'contoso.onmicrosoft.com' } | Should -Throw -ExpectedMessage "Invalid PackageName 'git%site%'*"
        Should -Invoke Add-CIPPPackagedApplication -Times 0 -Exactly
    }
}
