# Pester tests for Set-CIPPMailboxArchive: enabling an archive that already exists is not a failure.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $headers, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$($Exception.Exception.Message)" } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Set-CIPPMailboxArchive.ps1')
}

Describe 'Set-CIPPMailboxArchive' {
    It 'reports success when the mailbox already has an archive' {
        Mock New-ExoRequest { throw "Recipient maria@contoso.com already has an archive. This task doesn't support multiple archives per recipient." }
        Set-CIPPMailboxArchive -UserID 'maria@contoso.com' -TenantFilter 'contoso.com' -ArchiveEnabled $true | Should -Be 'The archive for maria@contoso.com is already enabled'
    }

    It 'still fails on any other error' {
        Mock New-ExoRequest { throw 'The mailbox was not found.' }
        { Set-CIPPMailboxArchive -UserID 'maria@contoso.com' -TenantFilter 'contoso.com' -ArchiveEnabled $true } | Should -Throw '*Failed to set archive*'
    }
}
