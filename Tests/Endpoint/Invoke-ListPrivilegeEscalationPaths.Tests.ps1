# Pester tests for Invoke-ListPrivilegeEscalationPaths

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
    function Get-CIPPPartnerTenantList { }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$Exception" } }

    # Only the cache and table reads are mocked: the report runs through the real role assignment, catalog and paging helpers.
    foreach ($FunctionName in 'Get-CippErrorStatusCode', 'Get-CIPPReportPage', 'Get-CIPPPrivilegedRoleTemplateIds', 'Get-CIPPPIMRoleAssignments', 'Get-CIPPRiskyPermissionCatalog', 'Invoke-ListPrivilegeEscalationPaths') {
        $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter "$FunctionName.ps1" -File -ErrorAction SilentlyContinue |
            Select-Object -First 1 -ExpandProperty FullName
        if (-not $FunctionPath) { throw "Could not locate $FunctionName.ps1 under Modules/" }
        . $FunctionPath
    }

    $script:OriginalRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot

    $script:GlobalAdmin = '62e90394-69f5-4237-9190-012177145e10'
    $script:PrivilegedRoleAdmin = 'e8611ab8-c189-46e8-94e1-60213ab1f814'
    $script:UserAdmin = 'fe930be7-5e62-47db-91af-98c3a49a38b1'
    $script:ApplicationAdmin = '9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3'
    $script:GlobalReader = 'f2ef992c-3afb-46b9-b7cf-a126ee74c451'
    $script:TeamsAdmin = '69091246-20e8-4a56-aa4d-066075b2a7a8'
    $script:EscalationPermissionId = (Get-CIPPRiskyPermissionCatalog).Entries.Where({ $_.type -eq 'Application' -and $_.api -eq 'Microsoft Graph' -and $_.name -eq 'RoleManagement.ReadWrite.Directory' })[0].id
    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:RolesSynced = [datetime]'2026-11-30T02:00:00Z'
    $script:GroupsSynced = [datetime]'2026-11-29T02:00:00Z'

    function New-Request {
        param([hashtable]$Query)
        [pscustomobject]@{ Query = [pscustomobject]$Query; Headers = @{}; Params = @{ CIPPEndpoint = 'ListPrivilegeEscalationPaths' } }
    }

    function New-Principal {
        param($Id, $Type, $Name)
        [pscustomobject]@{
            id                = $Id
            '@odata.type'     = "#microsoft.graph.$Type"
            displayName       = $Name
            userPrincipalName = if ($Type -eq 'user') { "$Id@contoso.com" }
            appId             = if ($Type -eq 'servicePrincipal') { "appid-$Id" }
        }
    }

    function New-Instance {
        param($Principal, $RoleId)
        [pscustomobject]@{ principalId = $Principal.id; principal = $Principal; roleDefinitionId = $RoleId; directoryScopeId = '/'; assignmentType = 'Assigned'; memberType = 'Direct'; endDateTime = $null }
    }

    function Get-Paths {
        param([hashtable]$Query = @{ tenantFilter = $script:Tenant })
        @((Invoke-ListPrivilegeEscalationPaths -Request (New-Request $Query) -TriggerMetadata $null).Body)
    }
}

AfterAll {
    $env:CIPPRootPath = $script:OriginalRootPath
}

Describe 'Invoke-ListPrivilegeEscalationPaths' {
    BeforeEach {
        $script:Cache = @{
            "$script:Tenant|RoleDefinitions" = @(
                [pscustomobject]@{ id = $script:GlobalAdmin; templateId = $script:GlobalAdmin; displayName = 'Global Administrator'; isBuiltIn = $true; isPrivileged = $true }
                [pscustomobject]@{ id = $script:PrivilegedRoleAdmin; templateId = $script:PrivilegedRoleAdmin; displayName = 'Privileged Role Administrator'; isBuiltIn = $true; isPrivileged = $true }
                [pscustomobject]@{ id = $script:UserAdmin; templateId = $script:UserAdmin; displayName = 'User Administrator'; isBuiltIn = $true; isPrivileged = $true }
                [pscustomobject]@{ id = $script:ApplicationAdmin; templateId = $script:ApplicationAdmin; displayName = 'Application Administrator'; isBuiltIn = $true; isPrivileged = $true }
                [pscustomobject]@{ id = $script:GlobalReader; templateId = $script:GlobalReader; displayName = 'Global Reader'; isBuiltIn = $true; isPrivileged = $true }
                [pscustomobject]@{ id = $script:TeamsAdmin; templateId = $script:TeamsAdmin; displayName = 'Teams Administrator'; isBuiltIn = $true; isPrivileged = $false }
            )
        }
        $script:Counts = @{
            RoleAssignments = @([pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'RoleAssignments-Count'; DataCount = 5; Timestamp = $script:RolesSynced })
            Groups          = @([pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'Groups-Count'; DataCount = 2; Timestamp = $script:GroupsSynced })
        }
        $script:TenantList = @([pscustomobject]@{ defaultDomainName = $script:Tenant; customerId = 'contoso-id' })

        Mock Get-CIPPDbItem { $script:Counts[$Type] }
        Mock New-CIPPDbRequest {
            $Items = $script:Cache["$TenantFilter|$Type"]
            if ($Id) { $Items = @($Items).Where({ $_.id -in $Id }) }
            if ($null -ne $Items) { $Items }
        }
        Mock Get-Tenants { $script:TenantList }
        Mock Get-CIPPPartnerTenantList { [pscustomobject]@{ partnerTenantId = 'partner-id' } }
        Mock Write-LogMessage {}
    }

    It 'returns 400 without a tenant' {
        $Response = Invoke-ListPrivilegeEscalationPaths -Request (New-Request @{}) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        Should -Invoke Get-CIPPDbItem -Times 0
    }

    It 'returns 404 when the tenant has no role data cached' {
        $script:Counts = @{}

        $Response = Invoke-ListPrivilegeEscalationPaths -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([HttpStatusCode]::NotFound)
        $Response.Body.Results | Should -BeLike '*Sync the report data first*'
        Should -Invoke New-CIPPDbRequest -Times 0
    }

    It 'returns 500 and logs when the cache cannot be read' {
        Mock Get-CIPPDbItem { throw 'Table unavailable' }

        $Response = Invoke-ListPrivilegeEscalationPaths -Request (New-Request @{ tenantFilter = $script:Tenant }) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([HttpStatusCode]::InternalServerError)
        Should -Invoke Write-LogMessage -Times 1 -Exactly
    }

    Context 'groups that hold a role' {
        BeforeEach {
            $script:Alice = New-Principal -Id 'alice' -Type 'user' -Name 'Alice'
            $script:Bob = New-Principal -Id 'bob' -Type 'user' -Name 'Bob'
            $script:Gary = New-Principal -Id 'gary' -Type 'user' -Name 'Gary'
            $script:Admins = New-Principal -Id 'group-admins' -Type 'group' -Name 'Global Admins'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(
                New-Instance -Principal $script:Admins -RoleId $script:GlobalAdmin
                New-Instance -Principal $script:Gary -RoleId $script:GlobalAdmin
            )
            $script:Cache["$script:Tenant|Groups"] = @(
                [pscustomobject]@{ id = 'group-admins'; displayName = 'Global Admins'; isAssignableToRole = $true; members = @($script:Alice); owners = @($script:Alice, $script:Bob, $script:Gary) }
            )
        }

        It 'lists an owner who is not a member and does not already hold Global Administrator' {
            $Paths = Get-Paths

            $Paths.Count | Should -Be 1
            $Paths[0].Path | Should -Be 'Group owner'
            $Paths[0].PrincipalId | Should -Be 'bob'
            $Paths[0].PrincipalType | Should -Be 'User'
            $Paths[0].Severity | Should -Be 'Critical'
            $Paths[0].Reaches | Should -Be @('Global Administrator')
            $Paths[0].Through | Should -Be 'Global Admins'
            $Paths[0].ThroughId | Should -Be 'group-admins'
            $Paths[0].RoleDefinitionId | Should -BeNullOrEmpty
            $Paths[0].Tenant | Should -Be $script:Tenant
            $Paths[0].CacheTimestamp | Should -Be $script:GroupsSynced
        }

        It 'flags a role-holding group that is not role-assignable' {
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(New-Instance -Principal $script:Admins -RoleId $script:UserAdmin)
            $script:Cache["$script:Tenant|Groups"] = @([pscustomobject]@{ id = 'group-admins'; displayName = 'User Admins'; isAssignableToRole = $false; members = @($script:Alice); owners = @() })

            $Paths = (Get-Paths).Where({ $_.Path -eq 'Unprotected group' })

            $Paths.Count | Should -Be 1
            $Paths[0].PrincipalType | Should -Be 'Group'
            $Paths[0].Severity | Should -Be 'High'
            $Paths[0].Reaches | Should -Be @('User Administrator')
        }

        It 'treats a group without the role-assignable flag as unprotected, as Graph leaves it empty for those' {
            $script:Cache["$script:Tenant|Groups"] = @([pscustomobject]@{ id = 'group-admins'; displayName = 'Global Admins'; members = @($script:Alice); owners = @() })

            $Paths = Get-Paths

            $Paths.Count | Should -Be 1
            $Paths[0].Path | Should -Be 'Unprotected group'
        }

        It 'returns nothing when a protected group has no owner outside its members' {
            $script:Cache["$script:Tenant|Groups"] = @([pscustomobject]@{ id = 'group-admins'; displayName = 'Global Admins'; isAssignableToRole = $true; members = @($script:Alice); owners = @($script:Alice) })

            Get-Paths | Should -BeNullOrEmpty
        }

        It 'flags an unprotected group whose members can activate membership of the role-holding group' {
            $Helpdesk = New-Principal -Id 'group-helpdesk' -Type 'group' -Name 'Helpdesk'
            $script:Cache["$script:Tenant|Groups"] = @(
                [pscustomobject]@{ id = 'group-admins'; displayName = 'Global Admins'; isAssignableToRole = $true; members = @($script:Alice); owners = @() }
                [pscustomobject]@{ id = 'group-helpdesk'; displayName = 'Helpdesk'; isAssignableToRole = $false; members = @(); owners = @() }
            )
            $script:Cache["$script:Tenant|PIMGroupEligibilitySchedules"] = @(
                [pscustomobject]@{ groupId = 'group-admins'; principalId = 'group-helpdesk'; principal = $Helpdesk; status = 'Provisioned' }
                [pscustomobject]@{ groupId = 'group-admins'; principalId = 'bob'; principal = $script:Bob; status = 'Provisioned' }
                [pscustomobject]@{ groupId = 'group-other'; principalId = 'group-helpdesk'; principal = $Helpdesk; status = 'Provisioned' }
            )

            $Paths = Get-Paths

            $Paths.Count | Should -Be 1
            $Paths[0].Path | Should -Be 'Unprotected group'
            $Paths[0].PrincipalId | Should -Be 'group-helpdesk'
            $Paths[0].Through | Should -Be 'Global Admins'
            $Paths[0].Reaches | Should -Be @('Global Administrator')
        }
    }

    Context 'User Administrator and Groups Administrator' {
        BeforeEach {
            $script:GroupsAdmin = 'fdd7a751-b60b-444a-984c-02652fe8fa1c'
            $script:Cache["$script:Tenant|RoleDefinitions"] = @(
                $script:Cache["$script:Tenant|RoleDefinitions"]
                [pscustomobject]@{ id = $script:GroupsAdmin; templateId = $script:GroupsAdmin; displayName = 'Groups Administrator'; isBuiltIn = $true; isPrivileged = $false }
            )
            $script:Uma = New-Principal -Id 'uma' -Type 'user' -Name 'Uma'
            $script:Greta = New-Principal -Id 'greta' -Type 'user' -Name 'Greta'
            $script:Gary = New-Principal -Id 'gary' -Type 'user' -Name 'Gary'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(
                New-Instance -Principal $script:Uma -RoleId $script:UserAdmin
                New-Instance -Principal $script:Greta -RoleId $script:GroupsAdmin
                New-Instance -Principal $script:Gary -RoleId $script:UserAdmin
                New-Instance -Principal $script:Gary -RoleId $script:GlobalAdmin
            )
        }

        It 'lists no holder when the tenant has no unprotected group in a role path' {
            Get-Paths | Should -BeNullOrEmpty
        }

        It 'lists every holder who is not a Global Administrator when a GDAP group is unprotected' {
            $script:Cache["$script:Tenant|GDAPAccessAssignments"] = @(
                [pscustomobject]@{ id = 'gdap-pra'; roles = @([pscustomobject]@{ roleDefinitionId = $script:PrivilegedRoleAdmin; customerCount = 66 }) }
            )
            $script:Cache["$script:Tenant|Groups"] = @(
                [pscustomobject]@{ id = 'gdap-pra'; displayName = 'M365 GDAP Privileged Role Administrator'; members = @(); owners = @() }
            )

            $Paths = @(Get-Paths).Where({ $_.Path -eq 'Group management role' })

            $Paths.PrincipalId | Should -Be @('uma', 'greta')
            $Paths[0].Through | Should -Be 'User Administrator'
            $Paths[0].Severity | Should -Be 'Critical'
            $Paths[0].Reaches | Should -Be @('Privileged Role Administrator in 66 customer tenants')
            $Paths[0].Explanation | Should -Be 'Holds User Administrator (Permanent), which can add members to any group that is not role-assignable. In this tenant that opens: M365 GDAP Privileged Role Administrator.'
            $Paths[0].RoleDefinitionId | Should -Be $script:UserAdmin
            $Paths[1].Through | Should -Be 'Groups Administrator'
            $Paths[1].RoleDefinitionId | Should -Be $script:GroupsAdmin
        }

        It 'leaves out a partner tenant''s groups that only hold either role in customer tenants' {
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(New-Instance -Principal $script:Gary -RoleId $script:GlobalAdmin)
            $script:Cache["$script:Tenant|GDAPAccessAssignments"] = @(
                [pscustomobject]@{ id = 'gdap-users'; roles = @([pscustomobject]@{ roleDefinitionId = $script:UserAdmin; customerCount = 66 }, [pscustomobject]@{ roleDefinitionId = $script:GlobalReader; customerCount = 66 }) }
                [pscustomobject]@{ id = 'gdap-groups'; roles = @([pscustomobject]@{ roleDefinitionId = $script:GroupsAdmin; customerCount = 2 }) }
            )
            $script:Cache["$script:Tenant|Groups"] = @(
                [pscustomobject]@{ id = 'gdap-users'; displayName = 'M365 GDAP User Administrator'; members = @($script:Uma); owners = @() }
                [pscustomobject]@{ id = 'gdap-groups'; displayName = 'M365 GDAP Groups Administrator'; members = @($script:Greta); owners = @() }
            )

            Get-Paths | Should -BeNullOrEmpty
        }
    }

    Context 'apps that hold privileged access' {
        BeforeEach {
            $script:Carol = New-Principal -Id 'carol' -Type 'user' -Name 'Carol'
            $script:Gary = New-Principal -Id 'gary' -Type 'user' -Name 'Gary'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(New-Instance -Principal $script:Gary -RoleId $script:GlobalAdmin)
            $script:Cache["$script:Tenant|Apps"] = @(
                [pscustomobject]@{ id = 'app-object-1'; appId = 'appid-sp-1'; displayName = 'Automation'; owners = @($script:Carol, $script:Gary) }
                [pscustomobject]@{ id = 'app-object-2'; appId = 'appid-other'; displayName = 'Unrelated'; owners = @($script:Carol) }
            )
        }

        It 'lists the owners of an app registration whose app holds an escalation permission' {
            $script:Cache["$script:Tenant|AppRoleAssignments"] = @(
                [pscustomobject]@{ principalId = 'sp-1'; resourceDisplayName = 'Microsoft Graph'; appRoleId = $script:EscalationPermissionId; servicePrincipalAppId = 'appid-sp-1'; servicePrincipalDisplayName = 'Automation' }
                [pscustomobject]@{ principalId = 'sp-9'; resourceDisplayName = 'Microsoft Graph'; appRoleId = '00000000-0000-0000-0000-000000000000'; servicePrincipalAppId = 'appid-other'; servicePrincipalDisplayName = 'Unrelated' }
            )

            $Paths = Get-Paths

            $Paths.Count | Should -Be 1
            $Paths[0].Path | Should -Be 'App owner'
            $Paths[0].PrincipalId | Should -Be 'carol'
            $Paths[0].Severity | Should -Be 'Critical'
            $Paths[0].Reaches | Should -Be @('RoleManagement.ReadWrite.Directory')
            $Paths[0].Through | Should -Be 'Automation'
            $Paths[0].ThroughId | Should -Be 'app-object-1'
            $Paths[0].CacheTimestamp | Should -Be $script:RolesSynced
        }

        It 'lists the owners of an app registration whose app holds a privileged role' {
            $ServicePrincipal = New-Principal -Id 'sp-1' -Type 'servicePrincipal' -Name 'Automation'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(
                New-Instance -Principal $script:Gary -RoleId $script:GlobalAdmin
                New-Instance -Principal $ServicePrincipal -RoleId $script:UserAdmin
            )

            $Paths = (Get-Paths).Where({ $_.Path -eq 'App owner' })

            $Paths.Count | Should -Be 1
            $Paths[0].Severity | Should -Be 'High'
            $Paths[0].Reaches | Should -Be @('User Administrator')
        }

        It 'follows an app that holds its role as a member of a group' {
            $Admins = New-Principal -Id 'group-admins' -Type 'group' -Name 'User Admins'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(
                New-Instance -Principal $script:Gary -RoleId $script:GlobalAdmin
                New-Instance -Principal $Admins -RoleId $script:UserAdmin
            )
            $script:Cache["$script:Tenant|Groups"] = @(
                [pscustomobject]@{ id = 'group-admins'; displayName = 'User Admins'; isAssignableToRole = $true; members = @((New-Principal -Id 'sp-1' -Type 'servicePrincipal' -Name 'Automation')); owners = @() }
            )
            $script:Cache["$script:Tenant|ServicePrincipals"] = @([pscustomobject]@{ id = 'sp-1'; appId = 'appid-sp-1'; displayName = 'Automation' })

            $Paths = (Get-Paths).Where({ $_.Path -eq 'App owner' })

            $Paths.Count | Should -Be 1
            $Paths[0].PrincipalId | Should -Be 'carol'
            $Paths[0].Reaches | Should -Be @('User Administrator')
        }
    }

    Context 'administrator roles' {
        It 'lists holders of a takeover role who are not Global Administrators' {
            $Alice = New-Principal -Id 'alice' -Type 'user' -Name 'Alice'
            $Gary = New-Principal -Id 'gary' -Type 'user' -Name 'Gary'
            $Tina = New-Principal -Id 'tina' -Type 'user' -Name 'Tina'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(
                New-Instance -Principal $Gary -RoleId $script:GlobalAdmin
                New-Instance -Principal $Gary -RoleId $script:PrivilegedRoleAdmin
                New-Instance -Principal $Tina -RoleId $script:TeamsAdmin
                New-Instance -Principal $Tina -RoleId $script:UserAdmin
            )
            $script:Cache["$script:Tenant|RoleEligibilitySchedules"] = @(
                [pscustomobject]@{ id = 'e1'; principalId = 'alice'; principal = $Alice; roleDefinitionId = $script:PrivilegedRoleAdmin; directoryScopeId = '/'; status = 'Provisioned'; memberType = 'Direct'; scheduleInfo = [pscustomobject]@{ expiration = [pscustomobject]@{ type = 'noExpiration' } } }
            )

            $Paths = (Get-Paths).Where({ $_.PrincipalId -eq 'alice' })

            $Paths.Count | Should -Be 1
            $Paths[0].Path | Should -Be 'Administrator role'
            $Paths[0].Severity | Should -Be 'Critical'
            $Paths[0].Through | Should -Be 'Privileged Role Administrator'
            $Paths[0].Reaches | Should -Be @('Tenant takeover')
            $Paths[0].Explanation | Should -BeLike 'Holds Privileged Role Administrator (Eligible). Can assign any directory role*'
            $Paths.Explanation | Should -Not -Match '(Abuse|Critical|High|Medium|Low): '
            $Paths[0].RoleDefinitionId | Should -Be $script:PrivilegedRoleAdmin
            $Paths[0].RoleDisplayName | Should -Be 'Privileged Role Administrator'
            $Paths[0].DirectoryScopeId | Should -Be '/'
            $Paths[0].AssignmentType | Should -Be 'Eligible'
            $Paths[0].MemberType | Should -Be 'Direct'
            $Paths[0].PIMCapable | Should -BeTrue
        }
    }

    Context 'partner and GDAP relationships' {
        It 'lists groups in the partner tenant and in other organisations that hold a takeover role here' {
            $script:Cache["$script:Tenant|RoleAssignments"] = @(
                [pscustomobject]@{ id = 'a1'; principalId = 'gdap-own'; roleDefinitionId = $script:GlobalAdmin; directoryScopeId = '/'; foreignPrincipal = [pscustomobject]@{ TenantId = 'partner-id'; Type = 'Partner (GDAP)'; Name = 'M365 GDAP Global Administrator (Partner Inc)' } }
                [pscustomobject]@{ id = 'a2'; principalId = 'gdap-own'; roleDefinitionId = $script:PrivilegedRoleAdmin; directoryScopeId = '/'; foreignPrincipal = [pscustomobject]@{ TenantId = 'partner-id'; Type = 'Partner (GDAP)'; Name = 'M365 GDAP Global Administrator (Partner Inc)' } }
                [pscustomobject]@{ id = 'a3'; principalId = 'gdap-other'; roleDefinitionId = $script:ApplicationAdmin; directoryScopeId = '/'; foreignPrincipal = [pscustomobject]@{ TenantId = 'other-id'; Type = 'Foreign (likely GDAP)'; Name = 'Old MSP Ltd' } }
                [pscustomobject]@{ id = 'a4'; principalId = 'gdap-other'; roleDefinitionId = $script:GlobalReader; directoryScopeId = '/'; foreignPrincipal = [pscustomobject]@{ TenantId = 'other-id'; Type = 'Foreign (likely GDAP)'; Name = 'Old MSP Ltd' } }
                [pscustomobject]@{ id = 'a5'; principalId = 'gdap-reader'; roleDefinitionId = $script:GlobalReader; directoryScopeId = '/'; foreignPrincipal = [pscustomobject]@{ TenantId = 'other-id'; Type = 'Foreign (likely GDAP)'; Name = 'Old MSP Ltd' } }
                [pscustomobject]@{ id = 'a6'; principalId = 'gdap-users'; roleDefinitionId = $script:UserAdmin; directoryScopeId = '/'; foreignPrincipal = [pscustomobject]@{ TenantId = 'other-id'; Type = 'Foreign (likely GDAP)'; Name = 'Old MSP Ltd' } }
            )

            $Paths = Get-Paths

            $Paths.PrincipalId | Should -Be @('gdap-own', 'gdap-other')
            $Partner = $Paths.Where({ $_.PrincipalId -eq 'gdap-own' })[0]
            $Partner.Path | Should -Be 'Partner access (GDAP)'
            $Partner.PrincipalDisplayName | Should -Be 'M365 GDAP Global Administrator (Partner Inc)'
            $Partner.Severity | Should -Be 'Critical'
            $Partner.Reaches | Should -Be @('Global Administrator', 'Privileged Role Administrator')
            $Other = $Paths.Where({ $_.PrincipalId -eq 'gdap-other' })[0]
            $Other.Path | Should -Be 'Other organisation (GDAP)'
            $Other.PrincipalType | Should -Be 'Foreign (likely GDAP)'
            $Other.Severity | Should -Be 'Critical'
            $Other.Reaches | Should -Be @('Application Administrator')
            $Paths.Path | Should -Not -Contain 'GDAP group member'
        }

        It 'lists the members and owners of a partner tenant''s groups that hold takeover roles in customer tenants' {
            $script:TenantList = @([pscustomobject]@{ defaultDomainName = $script:Tenant; customerId = 'partner-id' })
            $script:Cache["$script:Tenant|GDAPAccessAssignments"] = @(
                [pscustomobject]@{ id = 'gdap-admins'; roles = @([pscustomobject]@{ roleDefinitionId = $script:GlobalAdmin; customerCount = 12 }, [pscustomobject]@{ roleDefinitionId = $script:ApplicationAdmin; customerCount = 1 }, [pscustomobject]@{ roleDefinitionId = $script:UserAdmin; customerCount = 12 }, [pscustomobject]@{ roleDefinitionId = $script:GlobalReader; customerCount = 12 }) }
                [pscustomobject]@{ id = 'gdap-teams'; roles = @([pscustomobject]@{ roleDefinitionId = $script:GlobalReader; customerCount = 12 }) }
            )
            $Dave = New-Principal -Id 'dave' -Type 'user' -Name 'Dave'
            $Erin = New-Principal -Id 'erin' -Type 'user' -Name 'Erin'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(New-Instance -Principal (New-Principal -Id 'gary' -Type 'user' -Name 'Gary') -RoleId $script:GlobalAdmin)
            $script:Cache["$script:Tenant|Groups"] = @(
                [pscustomobject]@{ id = 'gdap-admins'; displayName = 'M365 GDAP Global Administrator'; isAssignableToRole = $false; members = @($Erin); owners = @($Dave, $Erin) }
                [pscustomobject]@{ id = 'gdap-teams'; displayName = 'M365 GDAP Teams Administrator'; isAssignableToRole = $false; members = @($Erin); owners = @($Dave) }
            )

            $Paths = Get-Paths

            $Paths.Path | Should -Be @('GDAP group member', 'Unprotected GDAP group', 'GDAP group owner')
            $Paths[0].PrincipalId | Should -Be 'erin'
            $Paths[0].PrincipalUserPrincipalName | Should -Be 'erin@contoso.com'
            $Paths[0].Severity | Should -Be 'Critical'
            $Paths[0].Reaches | Should -Be @('Application Administrator in 1 customer tenant', 'Global Administrator in 12 customer tenants')
            $Paths[0].Through | Should -Be 'M365 GDAP Global Administrator'
            $Paths[0].ThroughId | Should -Be 'gdap-admins'
            $Paths[1].PrincipalId | Should -Be 'gdap-admins'
            $Paths[2].PrincipalId | Should -Be 'dave'
            $Paths[2].ThroughId | Should -Be 'gdap-admins'
        }

        It 'lists the members of a role-assignable GDAP group without flagging the group' {
            $script:TenantList = @([pscustomobject]@{ defaultDomainName = $script:Tenant; customerId = 'partner-id' })
            $script:Cache["$script:Tenant|GDAPAccessAssignments"] = @([pscustomobject]@{ id = 'gdap-admins'; roles = @([pscustomobject]@{ roleDefinitionId = $script:GlobalAdmin; customerCount = 3 }) })
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(New-Instance -Principal (New-Principal -Id 'gary' -Type 'user' -Name 'Gary') -RoleId $script:GlobalAdmin)
            $script:Cache["$script:Tenant|Groups"] = @([pscustomobject]@{ id = 'gdap-admins'; displayName = 'M365 GDAP Global Administrator'; isAssignableToRole = $true; members = @((New-Principal -Id 'erin' -Type 'user' -Name 'Erin')); owners = @() })

            $Paths = Get-Paths

            $Paths.Count | Should -Be 1
            $Paths[0].Path | Should -Be 'GDAP group member'
            $Paths[0].Reaches | Should -Be @('Global Administrator in 3 customer tenants')
        }
    }

    Context 'grouped by user' {
        It 'returns one row per holder with every path inside it' {
            $Alice = New-Principal -Id 'alice' -Type 'user' -Name 'Alice'
            $Bob = New-Principal -Id 'bob' -Type 'user' -Name 'Bob'
            $Gary = New-Principal -Id 'gary' -Type 'user' -Name 'Gary'
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(
                New-Instance -Principal $Gary -RoleId $script:GlobalAdmin
                New-Instance -Principal $Alice -RoleId $script:PrivilegedRoleAdmin
                New-Instance -Principal (New-Principal -Id 'sp-1' -Type 'servicePrincipal' -Name 'Automation') -RoleId $script:UserAdmin
            )
            $script:Cache["$script:Tenant|Apps"] = @([pscustomobject]@{ id = 'app-object-1'; appId = 'appid-sp-1'; displayName = 'Automation'; owners = @($Alice, $Bob) })

            $Holders = Get-Paths -Query @{ tenantFilter = $script:Tenant; GroupByPrincipal = $true }

            $Holders.PrincipalId | Should -Be @('alice', 'bob')
            $Holders[0].PrincipalUserPrincipalName | Should -Be 'alice@contoso.com'
            $Holders[0].Severity | Should -Be 'Critical'
            $Holders[0].PathCount | Should -Be 2
            $Holders[0].PathTypes | Should -Be @('Administrator role', 'App owner')
            $Holders[0].Through | Should -Be @('Automation', 'Privileged Role Administrator')
            $Holders[0].Reaches | Should -Be @('Tenant takeover', 'User Administrator')
            @($Holders[0].Paths).Path | Should -Be @('App owner', 'Administrator role')
            @($Holders[0].Paths)[0].ThroughId | Should -Be 'app-object-1'
            @($Holders[0].Paths)[1].RoleDefinitionId | Should -Be $script:PrivilegedRoleAdmin
            $Holders[1].Severity | Should -Be 'High'
            $Holders[1].PathCount | Should -Be 1
        }

        It 'returns nothing when the tenant has no path' {
            $script:Cache["$script:Tenant|RoleAssignmentScheduleInstances"] = @(New-Instance -Principal (New-Principal -Id 'gary' -Type 'user' -Name 'Gary') -RoleId $script:GlobalAdmin)

            Get-Paths -Query @{ tenantFilter = $script:Tenant; GroupByPrincipal = $true } | Should -BeNullOrEmpty
        }
    }

    Context 'paging' {
        BeforeEach {
            $Second = 'fabrikam.onmicrosoft.com'
            $script:TenantList = @(
                [pscustomobject]@{ defaultDomainName = $script:Tenant; customerId = 'contoso-id' }
                [pscustomobject]@{ defaultDomainName = $Second; customerId = 'fabrikam-id' }
            )
            $script:Counts.RoleAssignments = @(
                [pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'RoleAssignments-Count'; DataCount = 10000; Timestamp = $script:RolesSynced }
                [pscustomobject]@{ PartitionKey = $Second; RowKey = 'RoleAssignments-Count'; DataCount = 10000; Timestamp = $script:RolesSynced }
            )
            foreach ($Domain in $script:Tenant, $Second) {
                $script:Cache["$Domain|RoleAssignments"] = @(
                    [pscustomobject]@{ id = 'a1'; principalId = 'alice'; principal = (New-Principal -Id 'alice' -Type 'user' -Name 'Alice'); roleDefinitionId = $script:PrivilegedRoleAdmin; directoryScopeId = '/' }
                )
            }
        }

        It 'returns every tenant when the read is not paged' {
            (Get-Paths -Query @{ tenantFilter = 'AllTenants' }).Tenant | Should -Be @($script:Tenant, 'fabrikam.onmicrosoft.com')
        }

        It 'pages by whole tenants when asked' {
            $First = Invoke-ListPrivilegeEscalationPaths -Request (New-Request @{ tenantFilter = 'AllTenants'; manualPagination = $true; PageSize = 250 }) -TriggerMetadata $null
            @($First.Body.Results).Tenant | Should -Be @($script:Tenant)
            $First.Body.Metadata.nextLink | Should -Be $script:Tenant

            $Next = Invoke-ListPrivilegeEscalationPaths -Request (New-Request @{ tenantFilter = 'AllTenants'; manualPagination = $true; PageSize = 250; nextLink = $First.Body.Metadata.nextLink }) -TriggerMetadata $null
            @($Next.Body.Results).Tenant | Should -Be @('fabrikam.onmicrosoft.com')
            $Next.Body.Metadata.nextLink | Should -BeNullOrEmpty
        }
    }
}
