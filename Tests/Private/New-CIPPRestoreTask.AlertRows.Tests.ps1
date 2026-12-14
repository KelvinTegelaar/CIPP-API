BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Public = Join-Path $RepoRoot 'Modules/CIPPCore/Public'

    function Get-CIPPBackup { param($Type, $Name) }
    function Get-Tenants { param($TenantFilter) }
    function Get-CIPPTenantLookup { @{ 'contoso.onmicrosoft.com' = @{ customerId = 'contoso-id' } } }
    function Get-CIPPTable { param($TableName) }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }

    . (Join-Path $Public 'New-CIPPRestoreTask.ps1')

    $script:Blob = @{
        TenantFilter       = 'contoso.onmicrosoft.com'
        CippWebhookAlerts  = @(
            @{ PartitionKey = 'Webhookv2'; RowKey = 'w1'; Tenants = '[{"value":"contoso.onmicrosoft.com"}]'; type = 'Audit.Exchange'; ETag = 'W/"datetime''2026-12-10T04%3A04%3A03.9232350Z''"'; Timestamp = '2026-12-10T04:04:03.923235+00:00' }
        )
        CippScriptedAlerts = @(
            @{ PartitionKey = 'ScheduledTask'; RowKey = 's1'; Command = 'Get-CIPPAlertAdminPassword'; Tenant = 'contoso.onmicrosoft.com'; Hidden = $true; ETag = 'W/"datetime''2026-12-10T04%3A04%3A04.8561656Z''"'; Timestamp = '2026-12-10T04:04:04.8561656+00:00' }
        )
    } | ConvertTo-Json -Depth 10

    function Invoke-Restore {
        param([string]$Task)
        New-CIPPRestoreTask -Task $Task -TenantFilter 'contoso.onmicrosoft.com' -backup 'contoso_2026-12-10-0404' -overwrite $false -APINAME 'Restore' -Headers @{}
    }
}

Describe 'New-CIPPRestoreTask alert rows' {
    BeforeEach {
        Mock Get-CIPPBackup { [pscustomobject]@{ TenantFilter = 'contoso.onmicrosoft.com'; Backup = $script:Blob; BackupIsBlob = $true } }
        Mock Get-CIPPTable { @{ TableName = $TableName } }
        Mock Write-LogMessage { }
        Mock Add-CIPPAzDataTableEntity {
            foreach ($Row in @($Entity)) {
                if ($Row.Timestamp -is [datetime]) { throw "Unable to cast object of type 'System.DateTime' to type 'System.Nullable``1[System.DateTimeOffset]'." }
            }
        }
    }

    It 'restores a webhook alert row without its Timestamp and reports it restored' {
        $Result = Invoke-Restore -Task 'CippWebhookAlerts'
        $Result | Should -Contain 'Restored Webhook Alerts from backup'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $TableName -eq 'WebhookRules' -and @($Entity).Count -eq 1 -and @($Entity)[0].RowKey -eq 'w1' -and
            @($Entity)[0].Tenants -like '*contoso*' -and $null -eq @($Entity)[0].PSObject.Properties['Timestamp']
        }
    }

    It 'restores a scripted alert row without its Timestamp and reports it restored' {
        $Result = Invoke-Restore -Task 'CippScriptedAlerts'
        $Result | Should -Contain 'Restored Scripted Alerts from backup'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $TableName -eq 'ScheduledTasks' -and @($Entity).Count -eq 1 -and @($Entity)[0].RowKey -eq 's1' -and
            @($Entity)[0].Hidden -eq $true -and $null -eq @($Entity)[0].PSObject.Properties['Timestamp']
        }
    }
}
