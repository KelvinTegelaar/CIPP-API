# Pester tests for Set-CIPPDBCacheGDAPAccessAssignments

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function New-GraphGetRequest { param($uri, $tenantid) }
    function New-GraphBulkRequest { param($Requests, $tenantid, $Version) }
    function Add-CIPPDbItem { param($TenantFilter, $Type, $Data, [switch]$AddCount, [switch]$ClearOnEmpty) }
    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPPartnerTenantList { }
    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }

    foreach ($FunctionName in 'Get-CIPPDBCacheSchedule', 'Set-CIPPDBCacheGDAPAccessAssignments') {
        $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter "$FunctionName.ps1" -File -ErrorAction SilentlyContinue |
            Select-Object -First 1 -ExpandProperty FullName
        if (-not $FunctionPath) { throw "Could not locate $FunctionName.ps1 under Modules/" }
        . $FunctionPath
    }

    function New-AccessAssignment {
        param($GroupId, [string[]]$RoleIds, $Status = 'active')
        [pscustomobject]@{
            status          = $Status
            accessContainer = [pscustomobject]@{ accessContainerId = $GroupId; accessContainerType = 'securityGroup' }
            accessDetails   = [pscustomobject]@{ unifiedRoles = @($RoleIds.ForEach({ [pscustomobject]@{ roleDefinitionId = $_ } })) }
        }
    }
}

Describe 'Set-CIPPDBCacheGDAPAccessAssignments' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock Add-CIPPDbItem { }
        Mock Get-CIPPDbItem { }
        Mock Get-Tenants { [pscustomobject]@{ defaultDomainName = 'partner.onmicrosoft.com'; customerId = 'partner-id' } }
        Mock Get-CIPPPartnerTenantList { [pscustomobject]@{ partnerTenantId = 'partner-id' } }
        Mock Get-CIPPTable { @{ Context = 'tenantMode' } }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ state = 'PartnerTenantAvailable' } }
        Mock New-GraphGetRequest {
            [pscustomobject]@{ id = 'rel-1'; customer = [pscustomobject]@{ tenantId = 'customer-1' } }
            [pscustomobject]@{ id = 'rel-2'; customer = [pscustomobject]@{ tenantId = 'customer-2' } }
            [pscustomobject]@{ id = 'rel-3'; customer = [pscustomobject]@{ tenantId = 'customer-2' } }
        }
    }

    It 'stores each group with the roles it holds and how many customers it holds them in' {
        Mock New-GraphBulkRequest {
            [pscustomobject]@{ id = 'rel-1'; status = 200; body = [pscustomobject]@{ value = @((New-AccessAssignment 'group-ga' 'role-ga'), (New-AccessAssignment 'group-helpdesk' 'role-helpdesk', 'role-reader')) } }
            [pscustomobject]@{ id = 'rel-2'; status = 200; body = [pscustomobject]@{ value = @((New-AccessAssignment 'group-ga' 'role-ga'), (New-AccessAssignment 'group-old' 'role-ga' -Status 'deleted')) } }
            [pscustomobject]@{ id = 'rel-3'; status = 200; body = [pscustomobject]@{ value = @((New-AccessAssignment 'group-ga' 'role-ga')) } }
        }

        Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'partner.onmicrosoft.com'

        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $uri -like "*delegatedAdminRelationships?`$filter=status eq 'active'*" -and $tenantid -eq 'partner.onmicrosoft.com' }
        Should -Invoke New-GraphBulkRequest -Times 1 -Exactly -ParameterFilter {
            @($Requests).Count -eq 3 -and $Requests[0].url -eq '/tenantRelationships/delegatedAdminRelationships/rel-1/accessAssignments' -and $tenantid -eq 'partner.onmicrosoft.com'
        }
        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter {
            $GlobalAdmins = @($Data).Where({ $_.id -eq 'group-ga' })[0]
            $Helpdesk = @($Data).Where({ $_.id -eq 'group-helpdesk' })[0]
            $Type -eq 'GDAPAccessAssignments' -and $AddCount -and $ClearOnEmpty -and @($Data).Count -eq 2 -and
            @($GlobalAdmins.roles).Count -eq 1 -and $GlobalAdmins.roles[0].roleDefinitionId -eq 'role-ga' -and $GlobalAdmins.roles[0].customerCount -eq 2 -and
            @($Helpdesk.roles).Count -eq 2 -and $Helpdesk.roles[0].customerCount -eq 1
        }
    }

    It 'skips a tenant that is not a partner tenant' {
        Mock Get-Tenants { [pscustomobject]@{ defaultDomainName = 'contoso.onmicrosoft.com'; customerId = 'contoso-id' } }
        Mock New-GraphBulkRequest { }

        Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke New-GraphGetRequest -Times 0
        Should -Invoke Add-CIPPDbItem -Times 0
        Should -Invoke Get-CIPPAzDataTableEntity -Times 0
    }

    It 'removes the rows of a tenant that is no longer a partner tenant' {
        Mock Get-Tenants { [pscustomobject]@{ defaultDomainName = 'contoso.onmicrosoft.com'; customerId = 'contoso-id' } }
        Mock Get-CIPPDbItem { [pscustomobject]@{ PartitionKey = 'contoso.onmicrosoft.com'; RowKey = 'GDAPAccessAssignments-Count' } }

        Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'contoso.onmicrosoft.com'

        Should -Invoke New-GraphGetRequest -Times 0
        Should -Invoke Get-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $TenantFilter -eq 'contoso.onmicrosoft.com' -and $Type -eq 'GDAPAccessAssignments' -and $CountsOnly }
        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $Type -eq 'GDAPAccessAssignments' -and $ClearOnEmpty -and -not $AddCount -and @($Data).Count -eq 0 }
    }

    It 'collects for a partner that runs in Single Tenant mode, without reading the tenant mode' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ state = 'owntenant' } }
        Mock New-GraphBulkRequest {
            [pscustomobject]@{ id = 'rel-1'; status = 200; body = [pscustomobject]@{ value = @((New-AccessAssignment 'group-ga' 'role-ga')) } }
            [pscustomobject]@{ id = 'rel-2'; status = 200; body = [pscustomobject]@{ value = @() } }
            [pscustomobject]@{ id = 'rel-3'; status = 200; body = [pscustomobject]@{ value = @() } }
        }

        Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'partner.onmicrosoft.com'

        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { @($Data).Count -eq 1 -and $Data[0].id -eq 'group-ga' }
        Should -Invoke Get-CIPPAzDataTableEntity -Times 0
    }

    It 'writes and logs nothing in Single Tenant mode when Graph refuses the relationship list' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ state = 'owntenant' } }
        Mock New-GraphGetRequest { throw 'Forbidden' }
        Mock New-GraphBulkRequest { }

        { Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'partner.onmicrosoft.com' } | Should -Not -Throw

        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Filter -eq "PartitionKey eq 'Setting' and RowKey eq 'PartnerModeSetting'" }
        Should -Invoke Add-CIPPDbItem -Times 0
        Should -Invoke Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'logs and rethrows outside Single Tenant mode when Graph refuses the relationship list' {
        Mock New-GraphGetRequest { throw 'Forbidden' }
        Mock New-GraphBulkRequest { }

        { Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'partner.onmicrosoft.com' } | Should -Throw '*Forbidden*'

        Should -Invoke Add-CIPPDbItem -Times 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' }
    }

    It 'ignores relationships in which the tenant is the customer' {
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'rel-own'; customer = [pscustomobject]@{ tenantId = 'partner-id' } } }
        Mock New-GraphBulkRequest { }

        Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'partner.onmicrosoft.com'

        Should -Invoke New-GraphBulkRequest -Times 0
        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $ClearOnEmpty -and @($Data).Count -eq 0 }
        Should -Invoke Write-LogMessage -Times 0 -ParameterFilter { $sev -eq 'Error' }
    }

    It 'records an empty set when the partner has no active relationship' {
        Mock New-GraphGetRequest { }
        Mock New-GraphBulkRequest { }

        Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'partner.onmicrosoft.com'

        Should -Invoke New-GraphBulkRequest -Times 0
        Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $ClearOnEmpty -and @($Data).Count -eq 0 }
    }

    It 'writes nothing and rethrows when a relationship read fails' {
        Mock New-GraphBulkRequest {
            [pscustomobject]@{ id = 'rel-1'; status = 200; body = [pscustomobject]@{ value = @((New-AccessAssignment 'group-ga' 'role-ga')) } }
            [pscustomobject]@{ id = 'rel-2'; status = 403; body = [pscustomobject]@{ error = [pscustomobject]@{ message = 'Forbidden' } } }
        }

        { Set-CIPPDBCacheGDAPAccessAssignments -TenantFilter 'partner.onmicrosoft.com' } | Should -Throw '*rel-2*Forbidden*'
        Should -Invoke Add-CIPPDbItem -Times 0
    }

    It 'is collected nightly and listed in the cache type registry' {
        (Get-CIPPDBCacheSchedule).Graph.Types | Should -Contain 'GDAPAccessAssignments'
        $Registry = Get-Content (Join-Path $RepoRoot 'Config/CIPPDBCacheTypes.json') -Raw | ConvertFrom-Json
        $Registry.type | Should -Contain 'GDAPAccessAssignments'
    }
}
