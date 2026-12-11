BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:PreviousRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot

    function New-GraphGetRequest { [CmdletBinding()] param($uri, $tenantid) }
    function Write-LogMessage { [CmdletBinding()] param($message, $tenant, $API, $sev, $headers) }
    function Add-CIPPW32ScriptApplication { [CmdletBinding()] param($TenantFilter, $Properties) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/New-CIPPIntuneAppDeployment.ps1')

    function Get-SentProperties {
        param([hashtable]$Extra = @{})
        $Config = [ordered]@{ type = 'Win32ScriptApp'; Applicationname = 'Contoso Script'; installScript = 'Write-Output ok' }
        foreach ($Key in $Extra.Keys) { $Config[$Key] = $Extra[$Key] }
        $AppConfig = [pscustomobject]$Config | ConvertTo-Json | ConvertFrom-Json
        $null = New-CIPPIntuneAppDeployment -AppConfig $AppConfig -TenantFilter 'contoso.onmicrosoft.com'
        $script:SentProperties
    }
}

AfterAll {
    $env:CIPPRootPath = $script:PreviousRootPath
}

Describe 'New-CIPPIntuneAppDeployment Win32 script app run settings' {
    BeforeEach {
        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName New-GraphGetRequest -MockWith { @() }
        Mock -CommandName Add-CIPPW32ScriptApplication -MockWith { $script:SentProperties = $Properties; [pscustomobject]@{ id = 'app-0001' } }
    }

    It 'runs as the user when Install as System is off' {
        (Get-SentProperties -Extra @{ InstallAsSystem = $false; DisableRestart = $true }).runAsAccount | Should -Be 'user'
    }

    It 'allows a restart when Disable Restart is off' {
        (Get-SentProperties -Extra @{ InstallAsSystem = $true; DisableRestart = $false }).deviceRestartBehavior | Should -Be 'allow'
    }

    It 'runs as SYSTEM with restarts suppressed <Case>' -ForEach @(
        @{ Case = 'when both switches are on'; Extra = @{ InstallAsSystem = $true; DisableRestart = $true } }
        @{ Case = 'for a template saved without the switches'; Extra = @{} }
    ) {
        $Sent = Get-SentProperties -Extra $Extra
        $Sent.runAsAccount | Should -Be 'system'
        $Sent.deviceRestartBehavior | Should -Be 'suppress'
    }

    It 'keeps a stored runAsAccount and deviceRestartBehavior over the switches' {
        $Sent = Get-SentProperties -Extra @{ InstallAsSystem = $true; DisableRestart = $true; runAsAccount = 'user'; deviceRestartBehavior = 'force' }
        $Sent.runAsAccount | Should -Be 'user'
        $Sent.deviceRestartBehavior | Should -Be 'force'
    }
}
