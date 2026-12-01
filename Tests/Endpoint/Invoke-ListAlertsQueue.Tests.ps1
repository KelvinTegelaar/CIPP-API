# Alert Configuration lists an alert that targets a tenant group when the caller reaches any of its members. A role
# allowed every tenant but one sees groups only through the tenants it reaches, so a group-targeted alert must stay listed.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Get-Tenants { param([switch]$IncludeErrors, $TenantFilter) }
    function Test-CIPPAccess { param($Request, [switch]$TenantList) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/TenantGroups/Get-TenantGroups.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/TenantGroups/Expand-CIPPTenantGroups.ps1')
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListAlertsQueue.ps1' -File)[0].FullName

    function New-GroupSelector($Id) { [pscustomobject]@{ type = 'Group'; value = $Id; label = $Id } }
    function Get-ListedAlerts {
        $Response = Invoke-ListAlertsQueue -Request ([pscustomobject]@{ Query = @{}; Body = $null; Headers = @{} }) -TriggerMetadata $null
        @($Response.Body | ConvertFrom-Json)
    }
}

Describe 'Invoke-ListAlertsQueue for a role allowed all tenants except one' {
    BeforeEach {
        $script:TenantGroupsCache = $null
        $script:TenantGroupsResultCache = $null
        # The request scope New-CippCoreRequest stores for this role
        $script:CippAllowedTenantsStorage = [pscustomobject]@{ Value = @('t-allowed') }
        $script:CippAllowedGroupsStorage = [pscustomobject]@{ Value = @() }
        $script:CippGroupsVisibleByTenantStorage = [pscustomobject]@{ Value = $true }
        Mock Test-CIPPAccess { @('t-allowed') }
        Mock Get-Tenants {
            [pscustomobject]@{ customerId = 't-allowed'; displayName = 'Allowed Co'; defaultDomainName = 'allowed.example' }
            [pscustomobject]@{ customerId = 't-blocked'; displayName = 'Partner Co'; defaultDomainName = 'partner.example' }
        }
        Mock Get-CIPPAzDataTableEntity {
            switch ($TableName) {
                'TenantGroups' {
                    [pscustomobject]@{ RowKey = 'g-mixed'; Name = 'Mixed' }
                    [pscustomobject]@{ RowKey = 'g-blocked'; Name = 'Blocked only' }
                }
                'TenantGroupMembers' {
                    [pscustomobject]@{ GroupId = 'g-mixed'; customerId = 't-allowed' }
                    [pscustomobject]@{ GroupId = 'g-mixed'; customerId = 't-blocked' }
                    [pscustomobject]@{ GroupId = 'g-blocked'; customerId = 't-blocked' }
                }
                'WebhookRules' {
                    [pscustomobject]@{ RowKey = 'audit-mixed'; PartitionKey = 'Webhookv2'; Tenants = (ConvertTo-Json -InputObject @(New-GroupSelector 'g-mixed') -Compress) }
                    [pscustomobject]@{ RowKey = 'audit-blocked'; PartitionKey = 'Webhookv2'; Tenants = (ConvertTo-Json -InputObject @(New-GroupSelector 'g-blocked') -Compress) }
                }
                'ScheduledTasks' {
                    [pscustomobject]@{ RowKey = 'script-mixed'; PartitionKey = 'ScheduledTask'; hidden = $true; command = 'Get-CIPPAlertMFAAdmins'; Tenant = 'AllTenants'; Tenants = (ConvertTo-Json -InputObject @((New-GroupSelector 'g-mixed'), (New-GroupSelector 'g-blocked')) -Compress) }
                    [pscustomobject]@{ RowKey = 'script-legacy-mixed'; PartitionKey = 'ScheduledTask'; hidden = $true; command = 'Get-CIPPAlertMFAAdmins'; Tenant = 'g-mixed'; TenantGroup = (ConvertTo-Json -InputObject (New-GroupSelector 'g-mixed') -Compress) }
                    [pscustomobject]@{ RowKey = 'script-blocked'; PartitionKey = 'ScheduledTask'; hidden = $true; command = 'Get-CIPPAlertMFAAdmins'; Tenant = 'AllTenants'; Tenants = (ConvertTo-Json -InputObject @(New-GroupSelector 'g-blocked') -Compress) }
                }
            }
        }
    }
    AfterAll {
        $script:CippAllowedTenantsStorage = $null
        $script:CippAllowedGroupsStorage = $null
        $script:CippGroupsVisibleByTenantStorage = $null
    }

    It 'lists alerts targeting a group with a reachable member and hides those targeting only the blocked tenant' {
        @(Get-ListedAlerts).RowKey | Sort-Object | Should -Be @('audit-mixed', 'script-legacy-mixed', 'script-mixed')
        $Response = Invoke-ListAlertsQueue -Request ([pscustomobject]@{ Query = @{}; Body = $null; Headers = @{} }) -TriggerMetadata $null
        $Response.Body | Should -Not -Match 't-blocked|Partner Co|partner\.example'
    }

    It 'lists no group-targeted alerts for a role that does not see groups through its tenants' {
        $script:CippGroupsVisibleByTenantStorage.Value = $false
        @(Get-ListedAlerts) | Should -BeNullOrEmpty
    }
}
