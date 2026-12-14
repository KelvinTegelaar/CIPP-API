BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function Get-CIPPBackup { param($Type, $Name) }
    function Get-Tenants { param($TenantFilter) }
    function Get-CIPPTenantLookup { @{ 'contoso.onmicrosoft.com' = @{ customerId = 'contoso-id' } } }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdparams, [bool]$UseSystemMailbox) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }

    . (Join-Path $Public 'New-CIPPRestoreTask.ps1')

    function Invoke-PolicyRestore {
        param($Backup, $LivePolicies)
        $Stored = [pscustomobject]@{
            TenantFilter = 'contoso.onmicrosoft.com'
            antispam = @{
                policies = @(@{ Identity = 'Inbound'; Name = 'Inbound'; BulkThreshold = 6; IntraOrgFilterState = $Backup })
                rules    = @()
            } | ConvertTo-Json -Depth 5
        }
        Mock Get-CIPPBackup { $Stored }
        Mock New-ExoRequest {
            [pscustomobject]@{ Identity = 'Default'; IsDefault = $true; IntraOrgFilterState = 'Default' }
            $LivePolicies
        } -ParameterFilter { $cmdlet -eq 'Get-HostedContentFilterPolicy' }
        Mock New-ExoRequest { }
        Mock Write-LogMessage { }
        New-CIPPRestoreTask -Task 'antispam' -TenantFilter 'contoso.onmicrosoft.com' -backup 'contoso_2026-12-07-2245' -overwrite $true -APINAME 'Restore' -Headers @{}
    }
}

Describe 'New-CIPPRestoreTask anti-spam IntraOrgFilterState' {
    It 'creates a policy backed up at <Backup> sending <Sent>' -TestCases @(
        @{ Backup = 'Default'; Sent = $null }
        @{ Backup = 'HighConfidenceSpam'; Sent = 'HighConfidenceSpam' }
    ) {
        $null = Invoke-PolicyRestore -Backup $Backup -LivePolicies @()

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'New-HostedContentFilterPolicy' -and $cmdparams.BulkThreshold -eq 6 -and $cmdparams.IntraOrgFilterState -eq $Sent -and $cmdparams.ContainsKey('IntraOrgFilterState') -eq ($null -ne $Sent)
        }
    }

    It 'updates a policy at <Live> backed up at <Backup> sending <Sent>' -TestCases @(
        @{ Backup = 'Default'; Live = 'Default'; Sent = $null; Note = $false }
        @{ Backup = 'Default'; Live = 'HighConfidenceSpam'; Sent = 'HighConfidencePhish'; Note = $true }
        @{ Backup = 'HighConfidenceSpam'; Live = 'Default'; Sent = 'HighConfidenceSpam'; Note = $false }
        @{ Backup = 'Disabled'; Live = 'Spam'; Sent = 'Disabled'; Note = $false }
    ) {
        $Results = Invoke-PolicyRestore -Backup $Backup -LivePolicies @([pscustomobject]@{ Identity = 'Inbound'; IntraOrgFilterState = $Live })

        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'Set-HostedContentFilterPolicy' -and $cmdparams.BulkThreshold -eq 6 -and $cmdparams.IntraOrgFilterState -eq $Sent -and $cmdparams.ContainsKey('IntraOrgFilterState') -eq ($null -ne $Sent)
        }
        $Line = @($Results).Where({ $_ -like 'Restored Inbound from backup.*' })[0]
        $Line -like '*set to High confidence phishing, because Microsoft does not accept Default*' | Should -Be $Note
    }
}
