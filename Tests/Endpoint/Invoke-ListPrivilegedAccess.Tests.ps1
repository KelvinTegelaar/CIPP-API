# Pester tests for Invoke-ListPrivilegedAccess

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields, $Id) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }

    # Only the cache reads are mocked: the report runs through the real role assignment and paging helpers.
    foreach ($FunctionName in 'Get-CippErrorStatusCode', 'Get-CIPPReportPage', 'Get-CIPPPrivilegedRoleTemplateIds', 'Get-CIPPPIMRoleAssignments', 'Invoke-ListPrivilegedAccess') {
        $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter "$FunctionName.ps1" -File -ErrorAction SilentlyContinue |
            Select-Object -First 1 -ExpandProperty FullName
        if (-not $FunctionPath) { throw "Could not locate $FunctionName.ps1 under Modules/" }
        . $FunctionPath
    }

    $script:GlobalAdmin = '62e90394-69f5-4237-9190-012177145e10'
    $script:ExchangeAdmin = '29232cdf-9323-42fd-ade2-1d097af3e4de'
    $script:TeamsAdmin = '69091246-20e8-4a56-aa4d-066075b2a7a8'
    $script:CustomRole = 'aaaaaaaa-0000-0000-0000-000000000001'
    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:RolesSynced = [datetime]'2026-11-30T02:00:00Z'
    $script:GroupsSynced = [datetime]'2026-11-29T02:00:00Z'

    function New-Request {
        param([hashtable]$Query)
        [pscustomobject]@{ Query = [pscustomobject]$Query; Headers = @{}; Params = @{ CIPPEndpoint = 'ListPrivilegedAccess' } }
    }

    function New-Principal {
        param($Id, $Type, $Name)
        [pscustomobject]@{ id = $Id; '@odata.type' = "#microsoft.graph.$Type"; displayName = $Name; userPrincipalName = if ($Type -eq 'user') { "$Id@contoso.com" } }
    }

    function New-Instance {
        param($Principal, $RoleId, $End, $AssignmentType = 'Assigned')
        [pscustomobject]@{ principalId = $Principal.id; principal = $Principal; roleDefinitionId = $RoleId; directoryScopeId = '/'; assignmentType = $AssignmentType; memberType = 'Direct'; endDateTime = $End }
    }
}

Describe 'Invoke-ListPrivilegedAccess' {
    BeforeEach {
        $script:Cache = @{
            "$script:Tenant|RoleDefinitions" = @(
                [pscustomobject]@{ id = $script:GlobalAdmin; templateId = $script:GlobalAdmin; displayName = 'Global Administrator'; isBuiltIn = $true; isPrivileged = $true }
                [pscustomobject]@{ id = $script:ExchangeAdmin; templateId = $script:ExchangeAdmin; displayName = 'Exchange Administrator'; isBuiltIn = $true; isPrivileged = $true }
                [pscustomobject]@{ id = $script:TeamsAdmin; templateId = $script:TeamsAdmin; displayName = 'Teams Administrator'; isBuiltIn = $true; isPrivileged = $false }
                [pscustomobject]@{ id = $script:CustomRole; templateId = $script:CustomRole; displayName = 'Custom Privileged Role'; isBuiltIn = $false; isPrivileged = $true }
            )
        }
        $script:Counts = @{
            RoleAssignments = @([pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'RoleAssignments-Count'; DataCount = 5; Timestamp = $script:RolesSynced })
            Groups          = @([pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'Groups-Count'; DataCount = 2; Timestamp = $script:GroupsSynced })
        }

        Mock Get-CIPPDbItem { $script:Counts[$Type] }
        Mock New-CIPPDbRequest {
            $Items = $script:Cache["$TenantFilter|$Type"]
            if ($Id) { $Items = @($Items).Where({ $_.id -in $Id }) }
            if ($null -ne $Items) { $Items }
        }
        Mock Get-Tenants { @($script:Counts.RoleAssignments.PartitionKey).ForEach({ [pscustomobject]@{ defaultDomainName = $_ } }) }
        Mock Write-LogMessage {}
    }

    It 'returns 400 without a tenant' {
        $Response = Invoke-ListPrivilegedAccess -Request (New-Request @{}) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        Should -Invoke Get-CIPPDbItem -Times 0
    }

    It 'returns 404 when the tenant has no role data cached' {
        $script:Counts = @{}

        $Response = Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([HttpStatusCode]::NotFound)
        $Response.Body.Results | Should -BeLike '*Sync the report data first*'
        Should -Invoke New-CIPPDbRequest -Times 0
    }

    It 'returns 500 and logs when the cache cannot be read' {
        Mock Get-CIPPDbItem { throw 'Table unavailable' }

        $Response = Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([HttpStatusCode]::InternalServerError)
        Should -Invoke Write-LogMessage -Times 1 -Exactly
    }

    Context 'a tenant with PIM schedules cached' {
        BeforeEach {
            $Alice = New-Principal -Id 'alice' -Type 'user' -Name 'Alice'
            $Bob = New-Principal -Id 'bob' -Type 'user' -Name 'Bob'
            $App = New-Principal -Id 'app-1' -Type 'servicePrincipal' -Name 'Backup App'
            $Admins = New-Principal -Id 'group-admins' -Type 'group' -Name 'Exchange Admins'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(
                New-Instance -Principal $Alice -RoleId $script:GlobalAdmin
                New-Instance -Principal $Alice -RoleId $script:TeamsAdmin
                New-Instance -Principal $Admins -RoleId $script:ExchangeAdmin -End '2027-06-01T00:00:00Z'
                New-Instance -Principal $Admins -RoleId $script:TeamsAdmin
                New-Instance -Principal $App -RoleId $script:CustomRole
            )
            $script:Cache["$script:Tenant|RoleEligibilitySchedules"] = @(
                [pscustomobject]@{ id = 'e1'; principalId = 'bob'; principal = $Bob; roleDefinitionId = $script:GlobalAdmin; directoryScopeId = '/'; status = 'Provisioned'; memberType = 'Direct'; scheduleInfo = [pscustomobject]@{ expiration = [pscustomobject]@{ type = 'noExpiration' } } }
            )
            $script:Cache["$script:Tenant|Groups"] = @(
                [pscustomobject]@{ id = 'group-admins'; displayName = 'Exchange Admins'; members = @($Alice, $Bob, $App) }
                [pscustomobject]@{ id = 'group-other'; displayName = 'Unrelated'; members = @((New-Principal -Id 'carol' -Type 'user' -Name 'Carol')) }
            )
        }

        It 'replaces a role-holding group with its members and keeps only privileged roles' {
            $Response = Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null

            $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
            $Rows = @($Response.Body)
            $Rows.PrincipalId | Sort-Object | Should -Be @('alice', 'app-1', 'bob')

            $Alice = $Rows.Where({ $_.PrincipalId -eq 'alice' })[0]
            $Alice.Tenant | Should -Be $script:Tenant
            $Alice.PrincipalType | Should -Be 'User'
            $Alice.Roles | Should -Be @('Exchange Administrator', 'Global Administrator')
            $Alice.RoleCount | Should -Be 2
            $Alice.HeldThrough | Should -Be @('Direct', 'Group member')
            $Alice.Groups | Should -Be @('Exchange Admins')
            $Alice.HasPermanentAccess | Should -BeTrue

            $ViaGroup = @($Alice.Assignments).Where({ $_.Access -eq 'Group member' })[0]
            $ViaGroup.Role | Should -Be 'Exchange Administrator'
            $ViaGroup.Group | Should -Be 'Exchange Admins'
            $ViaGroup.AssignmentType | Should -Be 'Active'
            $ViaGroup.EndDateTime | Should -Be ([datetime]'2027-06-01T00:00:00Z').ToUniversalTime()
        }

        It 'lists a role held only as an eligibility, and service principals inside the group' {
            $Rows = @((Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null).Body)

            $Bob = $Rows.Where({ $_.PrincipalId -eq 'bob' })[0]
            $Bob.AssignmentTypes | Should -Be @('Active', 'Eligible')
            $Bob.HasPermanentAccess | Should -BeFalse

            $App = $Rows.Where({ $_.PrincipalId -eq 'app-1' })[0]
            $App.PrincipalType | Should -Be 'ServicePrincipal'
            $App.Roles | Should -Be @('Custom Privileged Role', 'Exchange Administrator')
        }

        It 'dates the rows by the groups cache when it is older than the role data' {
            $Rows = @((Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null).Body)

            $Rows[0].CacheTimestamp | Should -Be $script:GroupsSynced
        }

        It 'lists the group itself when its members are not cached' {
            $script:Cache["$script:Tenant|Groups"] = @()

            $Rows = @((Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null).Body)

            $Group = $Rows.Where({ $_.PrincipalId -eq 'group-admins' })[0]
            $Group.PrincipalType | Should -Be 'Group'
            $Group.DisplayName | Should -Be 'Exchange Admins'
            $Group.HeldThrough | Should -Be @('Direct')
            $Group.CacheTimestamp | Should -Be $script:RolesSynced
        }

        It 'adds the users who can join or own the group through PIM for Groups' {
            $script:Cache["$script:Tenant|PIMGroupEligibilitySchedules"] = @(
                [pscustomobject]@{ groupId = 'group-admins'; accessId = 'member'; status = 'Provisioned'; scheduleInfo = [pscustomobject]@{ expiration = [pscustomobject]@{ endDateTime = '2027-01-01T00:00:00Z' } }; eligibleUsers = @([pscustomobject]@{ id = 'dave'; displayName = 'Dave'; userPrincipalName = 'dave@contoso.com' }) }
                [pscustomobject]@{ groupId = 'group-admins'; accessId = 'owner'; status = 'Provisioned'; eligibleUsers = @([pscustomobject]@{ id = 'erin'; displayName = 'Erin'; userPrincipalName = 'erin@contoso.com' }) }
                [pscustomobject]@{ groupId = 'group-admins'; accessId = 'member'; status = 'Revoked'; eligibleUsers = @([pscustomobject]@{ id = 'frank'; displayName = 'Frank'; userPrincipalName = 'frank@contoso.com' }) }
                [pscustomobject]@{ groupId = 'group-other'; accessId = 'member'; status = 'Provisioned'; eligibleUsers = @([pscustomobject]@{ id = 'grace'; displayName = 'Grace'; userPrincipalName = 'grace@contoso.com' }) }
            )

            $Rows = @((Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null).Body)

            $Rows.PrincipalId | Should -Not -Contain 'frank'
            $Rows.PrincipalId | Should -Not -Contain 'grace'
            $Dave = $Rows.Where({ $_.PrincipalId -eq 'dave' })[0]
            $Dave.HeldThrough | Should -Be @('Eligible group member')
            $Dave.AssignmentTypes | Should -Be @('Eligible')
            $Dave.HasPermanentAccess | Should -BeFalse
            $Dave.Roles | Should -Be @('Exchange Administrator')
            $Rows.Where({ $_.PrincipalId -eq 'erin' })[0].HeldThrough | Should -Be @('Eligible group owner')
        }

        It 'returns one page as Results and Metadata when asked' {
            $Response = Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant; manualPagination = $true }) -TriggerMetadata $null

            $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
            @($Response.Body.Results).Count | Should -Be 3
            $Response.Body.Metadata.nextLink | Should -BeNullOrEmpty
        }
    }

    Context 'a tenant without PIM' {
        It 'expands a group found in the unified role assignments' {
            $Admins = New-Principal -Id 'group-admins' -Type 'group' -Name 'Global Admins'
            $script:Cache["$script:Tenant|RoleAssignments"] = @(
                [pscustomobject]@{ id = 'a1'; principalId = 'group-admins'; principal = $Admins; roleDefinitionId = $script:GlobalAdmin; directoryScopeId = '/' }
                [pscustomobject]@{ id = 'a2'; principalId = 'gdap-group'; roleDefinitionId = $script:GlobalAdmin; directoryScopeId = '/'; foreignPrincipal = [pscustomobject]@{ TenantId = 'partner'; Type = 'Partner (GDAP)'; Name = 'M365 GDAP Global Administrator (Partner Inc)' } }
            )
            $script:Cache["$script:Tenant|Groups"] = @([pscustomobject]@{ id = 'group-admins'; displayName = 'Global Admins'; members = @((New-Principal -Id 'alice' -Type 'user' -Name 'Alice')) })

            $Rows = @((Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null).Body)

            $Rows.PrincipalId | Sort-Object | Should -Be @('alice', 'gdap-group')
            $Alice = $Rows.Where({ $_.PrincipalId -eq 'alice' })[0]
            $Alice.HeldThrough | Should -Be @('Group member')
            $Alice.AssignmentTypes | Should -Be @('Permanent')
            $Partner = $Rows.Where({ $_.PrincipalId -eq 'gdap-group' })[0]
            $Partner.PrincipalType | Should -Be 'Partner (GDAP)'
            $Partner.DisplayName | Should -Be 'M365 GDAP Global Administrator (Partner Inc)'
        }

        It 'expands a group found only in the directory roles cache' {
            $script:Cache["$script:Tenant|Roles"] = @(
                [pscustomobject]@{ id = 'role-object'; roleTemplateId = $script:GlobalAdmin; displayName = 'Global Administrator'; members = @((New-Principal -Id 'group-admins' -Type 'group' -Name 'Global Admins')) }
            )
            $script:Cache["$script:Tenant|Groups"] = @([pscustomobject]@{ id = 'group-admins'; displayName = 'Global Admins'; members = @((New-Principal -Id 'alice' -Type 'user' -Name 'Alice')) })

            $Rows = @((Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null).Body)

            $Rows.PrincipalId | Should -Be @('alice')
            $Rows[0].Groups | Should -Be @('Global Admins')
        }
    }

    Context 'AllTenants' {
        BeforeEach {
            $Second = 'fabrikam.onmicrosoft.com'
            $script:Counts.RoleAssignments = @(
                [pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'RoleAssignments-Count'; DataCount = 10000; Timestamp = $script:RolesSynced }
                [pscustomobject]@{ PartitionKey = $Second; RowKey = 'RoleAssignments-Count'; DataCount = 10000; Timestamp = $script:RolesSynced }
            )
            foreach ($Domain in $script:Tenant, $Second) {
                $script:Cache["$Domain|RoleAssignments"] = @(
                    [pscustomobject]@{ id = 'a1'; principalId = 'alice'; principal = (New-Principal -Id 'alice' -Type 'user' -Name 'Alice'); roleDefinitionId = $script:GlobalAdmin; directoryScopeId = '/' }
                )
            }
        }

        It 'returns every tenant when the read is not paged' {
            $Response = Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = 'AllTenants' }) -TriggerMetadata $null

            $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
            @($Response.Body).Tenant | Should -Be @($script:Tenant, 'fabrikam.onmicrosoft.com')
        }

        It 'pages by whole tenants when asked' {
            $First = Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = 'AllTenants'; manualPagination = $true; PageSize = 250 }) -TriggerMetadata $null
            @($First.Body.Results).Tenant | Should -Be @($script:Tenant)
            $First.Body.Metadata.nextLink | Should -Be $script:Tenant

            $Next = Invoke-ListPrivilegedAccess -Request (New-Request @{ tenantFilter = 'AllTenants'; manualPagination = $true; PageSize = 250; nextLink = $First.Body.Metadata.nextLink }) -TriggerMetadata $null
            @($Next.Body.Results).Tenant | Should -Be @('fabrikam.onmicrosoft.com')
            $Next.Body.Metadata.nextLink | Should -BeNullOrEmpty
        }
    }
}
