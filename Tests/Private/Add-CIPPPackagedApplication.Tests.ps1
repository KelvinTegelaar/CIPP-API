# Pester tests for the request body Add-CIPPPackagedApplication sends when it creates the app.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function New-GraphPostRequest { [CmdletBinding()] param($Uri, $tenantid, $Body, $Type) }
    function Add-CIPPWin32LobAppContent { [CmdletBinding()] param($AppId, $FilePath, $FileName, $UnencryptedSize, $EncryptionInfo, $TenantFilter, $APIName, $Headers) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Add-CIPPPackagedApplication.ps1')

    function Get-SentBody {
        param($AppBody, [switch]$KeepCommandLines)
        $null = Add-CIPPPackagedApplication -AppBody $AppBody -TenantFilter 'contoso.onmicrosoft.com' -FilePath 'x.intunewin' -FileName 'x.intunewin' -UnencryptedSize 1 -EncryptionInfo @{} -KeepCommandLines:$KeepCommandLines
        $script:SentBody
    }

    function New-AppBody {
        param([string]$InstallCommand, [string]$UninstallCommand, [string]$Description)
        [pscustomobject]@{
            displayName          = 'Git for %tenantname%'
            description          = $Description
            installCommandLine   = $InstallCommand
            uninstallCommandLine = $UninstallCommand
            detectionRules       = @([pscustomobject]@{ path = '%programdata%\chocolatey\lib'; fileOrFolderName = 'git' })
        }
    }
}

Describe 'Add-CIPPPackagedApplication request body' {
    BeforeDiscovery {
        $Commands = @(
            @{ Name = 'a percent sign'; Command = "powershell.exe .\Install.ps1 -CustomArguments '--params %site% 100%'" }
            @{ Name = 'double quotes'; Command = 'powershell.exe .\Install.ps1 -CustomArguments ''--params "%site%" /S''' }
            @{ Name = 'backslashes'; Command = "powershell.exe .\Install.ps1 -CustomRepo '\\server\share\%site%\'" }
            @{ Name = 'non-ASCII text'; Command = "powershell.exe .\Install.ps1 -CustomArguments '--params Zoë %site% 日本'" }
        )
    }

    BeforeEach {
        Mock -CommandName New-GraphPostRequest -MockWith { $script:SentBody = $Body; [pscustomobject]@{ id = 'app-0001' } }
        Mock -CommandName Add-CIPPWin32LobAppContent -MockWith { }
    }

    It 'escapes every percent sign in a command line with <Name> when asked to keep it, and nothing else' -ForEach $Commands {
        $Uninstall = "powershell.exe .\Uninstall.ps1 -Server '%site%'"
        $Sent = Get-SentBody -AppBody (New-AppBody -InstallCommand $Command -UninstallCommand $Uninstall -Description $Command) -KeepCommandLines

        $Marker = [string][char]0x2400
        $Marked = New-AppBody -InstallCommand $Command.Replace('%', $Marker) -UninstallCommand $Uninstall.Replace('%', $Marker) -Description $Command
        $Sent | Should -BeExactly ($Marked | ConvertTo-Json).Replace($Marker, '\u0025')

        $Read = $Sent | ConvertFrom-Json
        $Read.installCommandLine | Should -BeExactly $Command
        $Read.uninstallCommandLine | Should -BeExactly $Uninstall
        $Read.description | Should -BeExactly $Command
        ($Sent -split "`n").Where({ $_ -match '^\s*"(un)?installCommandLine"' }) | Should -Not -Match '%'
        ($Sent -split "`n").Where({ $_ -match '^\s*"description"' }) | Should -Match '%site%'
    }

    It 'sends the body unchanged when not asked to keep the command lines' {
        $AppBody = New-AppBody -InstallCommand "powershell.exe .\Install.ps1 -CustomArguments '--params %site% 100%'" -UninstallCommand "powershell.exe .\Uninstall.ps1 -Server '%site%'" -Description 'Git'
        Get-SentBody -AppBody $AppBody | Should -BeExactly ($AppBody | ConvertTo-Json)
    }
}
