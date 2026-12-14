function Invoke-NinjaOneExtensionScheduler {
    $Table = Get-CIPPTable -TableName NinjaOneSettings
    $Settings = (Get-AzDataTableEntity @Table)
    $TimeSetting = ($Settings | Where-Object { $_.RowKey -eq 'NinjaSyncTime' }).SettingValue


    if (($TimeSetting | Measure-Object).count -ne 1) {
        [int]$TimeSetting = Get-Random -Minimum 1 -Maximum 95
        $AddObject = @{
            PartitionKey   = 'NinjaConfig'
            RowKey         = 'NinjaSyncTime'
            'SettingValue' = $TimeSetting
        }
        Add-AzDataTableEntity @Table -Entity $AddObject -Force
    }

    Write-Information "Ninja Time Setting: $TimeSetting"

    try {
        $LastRunTime = Get-Date(($Settings | Where-Object { $_.RowKey -eq 'NinjaLastRunTime' }).SettingValue)
    } catch {
        $LastRunTime = $Null
    }

    Write-Information "Last Run: $LastRunTime"

    $CurrentTime = Get-Date
    $CurrentInterval = ($CurrentTime.Hour * 4) + [math]::Floor($CurrentTime.Minute / 15)

    Write-Information "Current Interval: $CurrentInterval"

    $CIPPMapping = Get-CIPPTable -TableName CippMapping
    $Filter = "PartitionKey eq 'NinjaOneMapping'"
    $TenantsToProcess = Get-AzDataTableEntity @CIPPMapping -Filter $Filter | Where-Object { $Null -ne $_.IntegrationId -and $_.IntegrationId -ne '' }
    # Names each queued sync after its tenant (mapping rows only carry the tenant id).
    $TenantDomains = @{}
    $InstanceId = $null

    # Same check as the integration test button, once, before queuing a task per mapped tenant.
    $ApiCheck = {
        $ExtTable = Get-CIPPTable -TableName Extensionsconfig
        $NinjaConfig = ((Get-CIPPAzDataTableEntity @ExtTable).config | ConvertFrom-Json).NinjaOne
        [bool](Get-NinjaOneToken -configuration $NinjaConfig).access_token
    }

    if ($Null -eq $LastRunTime -or $LastRunTime -le (Get-Date).addhours(-25) -or $TimeSetting -eq $CurrentInterval) {
        Write-Information 'Executing'
        if ($TenantsToProcess -and -not (& $ApiCheck)) {
            Write-LogMessage -API 'NinjaOneSync' -message "NinjaOne API check failed, daily synchronization not queued for $(($TenantsToProcess | Measure-Object).count) tenants. Test the NinjaOne integration in Extensions." -Sev 'Error'
            $TenantsToProcess = @()
        }
        if ($TenantsToProcess) { foreach ($T in Get-Tenants -IncludeErrors) { $TenantDomains[$T.customerId] = $T.defaultDomainName } }
        $Batch = foreach ($Tenant in $TenantsToProcess | Sort-Object lastEndTime) {
            [PSCustomObject]@{
                'TenantFilter' = $TenantDomains[$Tenant.RowKey] ?? $Tenant.RowKey
                'NinjaAction'  = 'SyncTenant'
                'MappedTenant' = $Tenant
                'FunctionName' = 'NinjaOneQueue'
            }
        }

        if (($Batch | Measure-Object).Count -gt 0) {
            $InputObject = [PSCustomObject]@{
                OrchestratorName = 'NinjaOneOrchestrator'
                AllowCollision   = $false
                Priority         = 6
                MaxConcurrency   = 4
                Batch            = @($Batch)
            }
            #Write-Host ($InputObject | ConvertTo-Json)
            $InstanceId = Start-CIPPOrchestrator -InputObject $InputObject
            Write-Information "Started permissions orchestration with ID = '$InstanceId'"
        }

        $AddObject = @{
            PartitionKey   = 'NinjaConfig'
            RowKey         = 'NinjaLastRunTime'
            'SettingValue' = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffK')
        }
        Add-AzDataTableEntity @Table -Entity $AddObject -Force

        $Queued = if ("$InstanceId" -like '*-Skipped') { 'Skipped (a NinjaOne sync is still running)' } else { 'Queued' }
        Write-LogMessage -API 'NinjaOneSync' -message "NinjaOne Daily Synchronization $Queued for $(($TenantsToProcess | Measure-Object).count) Tenants" -Sev 'Info'

    } else {
        if ($LastRunTime -lt (Get-Date).AddMinutes(-90)) {
            $TenantsToProcess | ForEach-Object {
                if ($Null -ne $_.lastEndTime -and $_.lastEndTime -ne '') {
                    $_.lastEndTime = (Get-Date($_.lastEndTime))
                } else {
                    $_ | Add-Member -NotePropertyName lastEndTime -NotePropertyValue $Null -Force
                }

                if ($Null -ne $_.lastStartTime -and $_.lastStartTime -ne '') {
                    $_.lastStartTime = (Get-Date($_.lastStartTime))
                } else {
                    $_ | Add-Member -NotePropertyName lastStartTime -NotePropertyValue $Null -Force
                }
            }
            $CatchupTenants = $TenantsToProcess | Where-Object { ((($Null -eq $_.lastEndTime) -or ($_.lastStartTime -gt $_.lastEndTime)) -and ($_.lastStartTime -lt (Get-Date).AddHours(-3))) -or (($_.lastStartTime -lt $LastRunTime) -and ($Null -eq $_.lastEndTime -or $_.lastEndTime -lt $LastRunTime)) }
            if ($CatchupTenants -and -not (& $ApiCheck)) {
                Write-LogMessage -API 'NinjaOneSync' -message "NinjaOne API check failed, catchup synchronization not queued for $(($CatchupTenants | Measure-Object).count) tenants. Test the NinjaOne integration in Extensions." -Sev 'Warning'
                $CatchupTenants = @()
            }
            if ($CatchupTenants) { foreach ($T in Get-Tenants -IncludeErrors) { $TenantDomains[$T.customerId] = $T.defaultDomainName } }
            $Batch = foreach ($Tenant in $CatchupTenants) {
                [PSCustomObject]@{
                    TenantFilter = $TenantDomains[$Tenant.RowKey] ?? $Tenant.RowKey
                    NinjaAction  = 'SyncTenant'
                    MappedTenant = $Tenant
                    FunctionName = 'NinjaOneQueue'
                }
            }
            if (($Batch | Measure-Object).Count -gt 0) {
                $InputObject = [PSCustomObject]@{
                    OrchestratorName = 'NinjaOneOrchestrator'
                    AllowCollision   = $false
                    Priority         = 6
                    MaxConcurrency   = 4
                    Batch            = @($Batch)
                }
                #Write-Host ($InputObject | ConvertTo-Json)
                $InstanceId = Start-CIPPOrchestrator -InputObject $InputObject
                Write-Information "Started permissions orchestration with ID = '$InstanceId'"
            }

            if (($CatchupTenants | Measure-Object).count -gt 0) {
                $Queued = if ("$InstanceId" -like '*-Skipped') { 'Skipped (a NinjaOne sync is still running)' } else { 'Queued' }
                Write-LogMessage -API 'NinjaOneSync' -message "NinjaOne Synchronization Catchup $Queued for $(($CatchupTenants | Measure-Object).count) Tenants" -Sev 'Info'
            }

        }

    }
}
