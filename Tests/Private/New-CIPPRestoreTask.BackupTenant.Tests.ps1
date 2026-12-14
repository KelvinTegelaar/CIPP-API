# A tenant backup is restored only into the tenant it was taken from. The tenant id recorded on the
# backup row says whose it is; a row without one is matched on the tenant through its TenantFilter.
# Nothing is read from or written to the tenant when the backup is not its own.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function Get-CIPPBackup { param($Type, $Name) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function New-GraphGetRequest { param($uri, $tenantid) }
    function New-GraphPOSTRequest { param($uri, $tenantid, $body, $type) }
    function New-passwordString { 'P@ss' }
    function New-PwPushLink { param($Payload) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }
    function Get-NormalizedError { param($Message) $Message }

    . (Join-Path $Public 'Get-CIPPTenantLookup.ps1')
    . (Join-Path $Public 'New-CIPPRestoreTask.ps1')
    . (Join-Path $Public 'New-CIPPRestore.ps1')

    $script:TenantA = [pscustomobject]@{ customerId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; defaultDomainName = 'tenanta.com'; initialDomainName = 'tenanta.onmicrosoft.com' }
    $script:TenantB = [pscustomobject]@{ customerId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'; defaultDomainName = 'tenantb.com'; initialDomainName = 'tenantb.onmicrosoft.com' }

    # As the Tenants table answers: every tenant, or the ones that hold the value exactly as it is spelled.
    function Get-TestTenant {
        param($TenantFilter)
        foreach ($Tenant in $script:TenantA, $script:TenantB) {
            if (-not $TenantFilter -or $TenantFilter -cin $Tenant.customerId, $Tenant.defaultDomainName, $Tenant.initialDomainName) { $Tenant }
        }
    }

    function New-BackupRow {
        param($Tenant, $CustomerId)
        $Row = [pscustomobject]@{
            PartitionKey        = 'ScheduledBackup'
            RowKey              = 'named-by-the-test'
            CippCustomVariables = @([pscustomobject]@{ RowKey = 'sitecode'; Value = 'value-from-the-backup'; Description = 'd' })
            users               = @([pscustomobject]@{ id = 'u1'; userPrincipalName = 'a@tenanta.com'; displayName = 'A' })
        }
        if ($null -ne $Tenant) { $Row | Add-Member -NotePropertyName TenantFilter -NotePropertyValue $Tenant }
        if ($null -ne $CustomerId) { $Row | Add-Member -NotePropertyName customerId -NotePropertyValue $CustomerId }
        $Row
    }
}

Describe 'New-CIPPRestoreTask backup tenant' {
    BeforeEach {
        Mock Get-Tenants { Get-TestTenant -TenantFilter $TenantFilter }
        Mock Get-CIPPTable { @{ TableName = $TableName } }
        Mock Get-CIPPAzDataTableEntity { }
        Mock Add-CIPPAzDataTableEntity { }
        Mock New-GraphGetRequest { @() }
        Mock New-GraphPOSTRequest { }
        Mock Write-LogMessage { }
    }

    It 'restores a backup of the same tenant when the backup is stored under <Stored> and the restore names <Restore>' -ForEach @(
        @{ Stored = 'tenanta.com'; Restore = 'tenanta.com' }
        @{ Stored = 'TenantA.COM'; Restore = 'tenanta.com' }
        @{ Stored = 'tenanta.onmicrosoft.com'; Restore = 'tenanta.com' }
        @{ Stored = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; Restore = 'tenanta.com' }
        @{ Stored = 'tenanta.com'; Restore = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' }
    ) {
        Mock Get-CIPPBackup { New-BackupRow -Tenant $Stored }

        $Variables = New-CIPPRestoreTask -Task 'CippCustomVariables' -TenantFilter $Restore -backup 'b' -overwrite $true
        $Users = New-CIPPRestoreTask -Task 'users' -TenantFilter $Restore -backup 'b' -overwrite $false

        $Variables | Should -Contain 'Restored custom variable sitecode from backup'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $Entity.PartitionKey -eq $script:TenantA.customerId -and $Entity.RowKey -eq 'sitecode' -and $Entity.Value -eq 'value-from-the-backup'
        }
        $Users | Should -Contain 'Restored: 1 User from backup'
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $tenantid -eq $Restore }
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $tenantid -eq $Restore -and $type -eq 'POST' }
    }

    It 'refuses <Case> before anything is written' -ForEach @(
        @{ Case = 'a backup of another tenant'; Stored = 'tenantb.com'; Name = 'tenantb.com_2026-12-08-2037' }
        @{ Case = 'a backup of another tenant stored in another casing'; Stored = 'TENANTB.OnMicrosoft.com'; Name = 'TENANTB.OnMicrosoft.com_2026-12-08-2037' }
        @{ Case = 'a backup of another tenant stored under its tenant id'; Stored = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'; Name = 'b' }
        @{ Case = 'a backup of another tenant whose name starts with this tenant'; Stored = 'tenantb.com'; Name = 'tenanta.com_2026-12-08-2037' }
        @{ Case = 'a backup stored with spaces around the tenant'; Stored = ' tenanta.com '; Name = ' tenanta.com _2026-12-08-2037' }
        @{ Case = 'a backup stored under a domain no tenant has'; Stored = 'formerly-tenanta.com'; Name = 'formerly-tenanta.com_2026-12-08-2037' }
        @{ Case = 'a backup that names no tenant'; Stored = $null; Name = 'tenanta.com_2026-12-08-2037' }
    ) {
        Mock Get-CIPPBackup { New-BackupRow -Tenant $Stored }

        foreach ($Task in 'CippCustomVariables', 'users', 'CippWebhookAlerts') {
            $Thrown = { New-CIPPRestoreTask -Task $Task -TenantFilter 'tenanta.com' -backup $Name -overwrite $true } | Should -Throw -PassThru
            $Thrown.Exception | Should -BeOfType [System.ArgumentException]
            $Thrown.Exception.Message | Should -Be "Backup '$Name' could not be matched to tenanta.com, so nothing was restored. A backup can only be restored into the tenant it was taken from."
        }
        Should -Invoke Get-CIPPTable -Times 0 -Exactly
        Should -Invoke Get-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'restores a backup that records this tenant''s id after the tenant''s default domain changed' {
        Mock Get-CIPPBackup { New-BackupRow -Tenant 'formerly-tenanta.com' -CustomerId $script:TenantA.customerId }

        $Variables = New-CIPPRestoreTask -Task 'CippCustomVariables' -TenantFilter 'tenanta.com' -backup 'formerly-tenanta.com_2026-12-08-2037' -overwrite $true

        $Variables | Should -Contain 'Restored custom variable sitecode from backup'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.PartitionKey -eq $script:TenantA.customerId -and $Entity.RowKey -eq 'sitecode' }
    }

    It 'restores a backup that records this tenant''s id in another letter case' {
        Mock Get-CIPPBackup { New-BackupRow -Tenant 'tenanta.com' -CustomerId $script:TenantA.customerId.ToUpper() }

        $Variables = New-CIPPRestoreTask -Task 'CippCustomVariables' -TenantFilter 'tenanta.com' -backup 'tenanta.com_2026-12-08-2037' -overwrite $true

        $Variables | Should -Contain 'Restored custom variable sitecode from backup'
    }

    It 'refuses a backup that records <Case>, although its domain now belongs to this tenant' -ForEach @(
        @{ Case = 'another tenant''s id'; CustomerId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' }
        @{ Case = 'the id of a tenant that is no longer in the tenant list'; CustomerId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd' }
        @{ Case = 'an empty id'; CustomerId = '' }
        @{ Case = 'a blank id'; CustomerId = '   ' }
        @{ Case = 'an id that is not text'; CustomerId = $false }
    ) {
        Mock Get-CIPPBackup { New-BackupRow -Tenant 'tenanta.com' -CustomerId $CustomerId }

        $Thrown = { New-CIPPRestoreTask -Task 'CippCustomVariables' -TenantFilter 'tenanta.com' -backup 'tenanta.com_2026-12-08-2037' -overwrite $true } | Should -Throw -PassThru

        $Thrown.Exception | Should -BeOfType [System.ArgumentException]
        $Thrown.Exception.Message | Should -Be "Backup 'tenanta.com_2026-12-08-2037' could not be matched to tenanta.com, so nothing was restored. A backup can only be restored into the tenant it was taken from."
        Should -Invoke Get-CIPPTable -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'reads only the tenant it restores into, and every tenant only when that read finds none' {
        Mock Get-CIPPBackup { New-BackupRow -Tenant 'tenanta.com' -CustomerId $script:TenantA.customerId }

        $Named = New-CIPPRestoreTask -Task 'users' -TenantFilter 'tenanta.com' -backup 'b' -overwrite $false
        Should -Invoke Get-Tenants -Times 1 -Exactly -ParameterFilter { $TenantFilter -eq 'tenanta.com' }
        Should -Invoke Get-Tenants -Times 0 -Exactly -ParameterFilter { -not $TenantFilter }

        $OtherCase = New-CIPPRestoreTask -Task 'users' -TenantFilter 'TENANTA.com' -backup 'b' -overwrite $false
        Should -Invoke Get-Tenants -Times 1 -Exactly -ParameterFilter { -not $TenantFilter }

        $Named | Should -Contain 'Restored: 1 User from backup'
        $OtherCase | Should -Contain 'Restored: 1 User from backup'
    }

    It 'refuses a backup that does not exist' {
        Mock Get-CIPPBackup { }

        $Thrown = { New-CIPPRestoreTask -Task 'CippCustomVariables' -TenantFilter 'tenanta.com' -backup 'tenanta.com_2020-01-01-0000' -overwrite $true } | Should -Throw -PassThru

        $Thrown.Exception | Should -BeOfType [System.ArgumentException]
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'refuses a restore into a tenant that is not in the tenant list' {
        Mock Get-CIPPBackup { New-BackupRow -Tenant 'tenantc.com' }

        { New-CIPPRestoreTask -Task 'CippCustomVariables' -TenantFilter 'tenantc.com' -backup 'tenantc.com_2026-12-08-2037' -overwrite $true } | Should -Throw -ExceptionType ([System.ArgumentException])

        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }
}

Describe 'New-CIPPRestore backup tenant, as the scheduler runs it' {
    BeforeEach {
        Mock Get-Tenants { Get-TestTenant -TenantFilter $TenantFilter }
        Mock Get-CIPPTable { @{ TableName = $TableName } }
        Mock Get-CIPPAzDataTableEntity { }
        Mock Add-CIPPAzDataTableEntity { }
        Mock New-GraphGetRequest { @() }
        Mock New-GraphPOSTRequest { }
        Mock Write-LogMessage { }
        # Push-ExecScheduledCommand round-trips the stored parameters through ConvertFrom-Json -AsHashtable.
        $script:RestoreValues = @{ backup = 'tenantb.com_2026-12-08-2037'; overwrite = $false; CippCustomVariables = $true; users = $true } |
            ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
    }

    It 'restores every selected category from the tenant''s own backup' {
        Mock Get-CIPPBackup { New-BackupRow -Tenant 'tenanta.com' }

        $Result = New-CIPPRestore -TenantFilter 'tenanta.com' -Type 'Scheduled' -RestoreValues $script:RestoreValues

        $Result | Should -Contain 'Restored custom variable sitecode from backup'
        $Result | Should -Contain 'Restored: 1 User from backup'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.PartitionKey -eq $script:TenantA.customerId }
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { $tenantid -eq 'tenanta.com' }
    }

    It 'restores no category from a backup of another tenant' {
        Mock Get-CIPPBackup { New-BackupRow -Tenant 'tenantb.com' }

        { New-CIPPRestore -TenantFilter 'tenanta.com' -Type 'Scheduled' -RestoreValues $script:RestoreValues } |
            Should -Throw -ExceptionType ([System.ArgumentException]) -ExpectedMessage "Backup 'tenantb.com_2026-12-08-2037' could not be matched to tenanta.com*"

        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }
}
