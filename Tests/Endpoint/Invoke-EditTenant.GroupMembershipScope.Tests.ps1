# Who may add one tenant to a tenant group, or remove it, through EditTenant.
#
# The access decision is the real one (Test-CIPPAccess, Test-CippRoleTenantScope, Assert-CippTenantAccess,
# Get-CippRoleScopeGroupId); only storage and the API-client lookup are mocked. Get-Tenants -TenantFilter
# is narrowed to the caller's tenant list, as the dispatcher's request scope does.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication'
    $PrivateAuthDir = Join-Path $RepoRoot 'Modules/CIPPCore/Private/Authentication'
    $FunctionPath = (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-EditTenant.ps1' -File)[0].FullName

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CippTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($Context, $Filter, $Property) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force, $OperationType) }
    function Remove-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors, [switch]$TriggerRefresh) }
    function Get-TenantGroups { param($GroupId, $TenantFilter, [switch]$SkipCache) }
    function Write-LogMessage { param($headers, $API, $tenant, $TenantId, $message, $Sev) }
    function Get-CippApiClient { param($AppId) }
    function Test-IpInRange { param($IPAddress, $Range) $false }
    function Get-CIPPRolePermissions { param($Role) }
    function Get-CippAccessScopeVersion { 'v1' }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/TenantGroups/Expand-CIPPTenantGroups.ps1')
    . (Join-Path $AuthDir 'Test-CippRoleTenantScope.ps1')
    . (Join-Path $AuthDir 'Expand-CippScopeTenantItem.ps1')
    . (Join-Path $AuthDir 'Get-CippAccessScopeRule.ps1')
    . (Join-Path $AuthDir 'Get-CippRoleScopeGroupId.ps1')
    . (Join-Path $AuthDir 'Assert-CippTenantAccess.ps1')
    . (Join-Path $AuthDir 'Test-CIPPAccess.ps1')
    . (Join-Path $PrivateAuthDir 'Get-CippRequestIPAddress.ps1')
    . (Join-Path $PrivateAuthDir 'Find-CippBaseRole.ps1')
    . $FunctionPath

    $script:CIPPFunctionPermissions = @{
        'Invoke-EditTenant' = @{ Role = 'Tenant.Config.ReadWrite'; Functionality = 'Entrypoint,AnyTenant' }
    }
    $script:CIPPBaseRoles = Get-Content (Join-Path $RepoRoot 'Config/cipp-roles.json') -Raw | ConvertFrom-Json

    $script:Tenants = @(
        [pscustomobject]@{ PartitionKey = 'Tenants'; RowKey = 't-a'; customerId = 't-a'; defaultDomainName = 'a.example'; displayName = 'A' }
        [pscustomobject]@{ PartitionKey = 'Tenants'; RowKey = 't-b'; customerId = 't-b'; defaultDomainName = 'b.example'; displayName = 'B' }
        [pscustomobject]@{ PartitionKey = 'Tenants'; RowKey = 't-blocked'; customerId = 't-blocked'; defaultDomainName = 'blocked.example'; displayName = 'Blocked' }
    )

    function New-GroupSelector($Id) { [pscustomobject]@{ type = 'Group'; value = $Id; label = $Id } }
    $ReadWrite = @('Tenant.Config.ReadWrite')
    # listrole and exceptrole are the callers under test; the holder roles only exist to make a group a role scope
    $script:Roles = @{
        listrole      = @{ Permissions = $ReadWrite; AllowedTenants = @('t-a'); BlockedTenants = @() }
        exceptrole    = @{ Permissions = $ReadWrite; AllowedTenants = @('AllTenants'); BlockedTenants = @('t-blocked') }
        identityrole  = @{ Permissions = $ReadWrite; AllowedTenants = @('t-a', (New-GroupSelector 'g-allowed-scope')); BlockedTenants = @() }
        unrestricted  = @{ Permissions = $ReadWrite; AllowedTenants = @('AllTenants'); BlockedTenants = @() }
        allowedholder = @{ Permissions = @('Identity.User.ReadWrite'); AllowedTenants = @((New-GroupSelector 'g-allowed-scope')); BlockedTenants = @() }
        blockedholder = @{ Permissions = @('Identity.User.ReadWrite'); AllowedTenants = @('AllTenants'); BlockedTenants = @((New-GroupSelector 'g-blocked-scope')) }
        dynamicholder = @{ Permissions = @('Identity.User.ReadWrite'); AllowedTenants = @((New-GroupSelector 'g-dynamic')); BlockedTenants = @() }
    }

    $script:Groups = @(
        [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = 'g-ordinary'; Name = 'Ordinary'; GroupType = 'static' }
        [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = 'g-allowed-scope'; Name = 'Allowed scope'; GroupType = 'static' }
        [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = 'g-blocked-scope'; Name = 'Blocked scope'; GroupType = 'static' }
        [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = 'g-feeder'; Name = 'Feeder'; GroupType = 'static' }
        [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = 'g-dynamic'; Name = 'Dynamic'; GroupType = 'dynamic'; DynamicRules = '[{"property":"tenantGroupMember","operator":"in","value":[{"label":"Feeder","value":"g-feeder"}]}]' }
    )

    function New-Member($GroupId, $CustomerId) {
        [pscustomobject]@{ PartitionKey = 'Member'; RowKey = '{0}-{1}' -f $GroupId, $CustomerId; GroupId = $GroupId; customerId = $CustomerId }
    }

    function Invoke-EditAs {
        param([string[]]$Role, [string]$CustomerId = 't-a', $TenantGroups, [switch]$SkipTenantNarrowing)
        $script:CallerRoles = $Role
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'EditTenant' }
            Headers = @{
                'x-ms-client-principal-idp'  = 'aad'
                'x-ms-client-principal-name' = '11111111-1111-1111-1111-111111111111'
                'x-forwarded-for'            = '1.2.3.4'
            }
            Query   = [pscustomobject]@{}
            Body    = [pscustomobject]@{ customerId = $CustomerId; tenantAlias = $null; tenantGroups = $TenantGroups }
        }
        $script:AllowedTenants = @('AllTenants')
        if (-not $SkipTenantNarrowing) { $script:AllowedTenants = @(Test-CIPPAccess -Request $Request -TenantList) }
        Invoke-EditTenant -Request $Request -TriggerMetadata $null
    }

    function New-Selection([string[]]$GroupId) { , @(foreach ($Id in $GroupId) { [pscustomobject]@{ groupId = $Id; groupName = $Id } }) }
}

Describe 'Invoke-EditTenant group membership access' {
    BeforeEach {
        $script:CippAccessScopeRuleCache = @{}
        $script:Members = @(New-Member 'g-ordinary' 't-blocked')
        # Groups the caller can see; $null for all of them
        $script:VisibleGroupIds = $null
        $script:RoleTableFails = $false

        Mock Write-LogMessage { }
        Mock Add-CIPPAzDataTableEntity { }
        Mock Remove-CIPPAzDataTableEntity { }
        Mock Get-CippTable { @{ Context = $TableName } }
        Mock Get-CippApiClient { [pscustomobject]@{ AppName = 'TestApp'; Role = $script:CallerRoles; IPRange = @('Any') } }
        Mock Get-CIPPRolePermissions {
            if (-not $script:Roles.ContainsKey($Role)) { throw "Role $Role not found." }
            $Definition = $script:Roles[$Role]
            [pscustomobject]@{ Role = $Role; Permissions = $Definition.Permissions; AllowedTenants = $Definition.AllowedTenants; BlockedTenants = $Definition.BlockedTenants; BlockedEndpoints = @() }
        }
        Mock Get-Tenants {
            if ($TenantFilter) {
                $script:Tenants.Where({ ($_.customerId -eq $TenantFilter -or $_.defaultDomainName -eq $TenantFilter) -and ($script:AllowedTenants -contains 'AllTenants' -or $script:AllowedTenants -contains $_.customerId) })
            } else {
                $script:Tenants
            }
        }
        Mock Get-TenantGroups {
            if ($GroupId) {
                $Group = $script:Groups.Where({ $_.RowKey -eq $GroupId })
                if ($Group) { [pscustomobject]@{ Id = $GroupId; Name = $Group[0].Name; Members = @($script:Members.Where({ $_.GroupId -eq $GroupId }).ForEach({ @{ customerId = $_.customerId } })) } }
            } elseif ($TenantFilter) {
                foreach ($Member in $script:Members.Where({ $_.customerId -eq $TenantFilter })) {
                    if ($null -eq $script:VisibleGroupIds -or $script:VisibleGroupIds -contains $Member.GroupId) { [pscustomobject]@{ Id = $Member.GroupId } }
                }
            }
        }
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'TenantGroups' { if ($Filter -like "*GroupType eq 'dynamic'*") { $script:Groups.Where({ $_.GroupType -eq 'dynamic' }) } else { $script:Groups } }
                'TenantGroupMembers' { $script:Members.Where({ $Filter -like "*'$($_.customerId)'*" }) }
                'CustomRoles' {
                    if ($script:RoleTableFails) { Write-Error 'The table service is unavailable' -ErrorAction $ErrorActionPreference; return }
                    foreach ($Name in $script:Roles.Keys) {
                        [pscustomobject]@{
                            PartitionKey   = 'CustomRoles'
                            RowKey         = $Name
                            AllowedTenants = ConvertTo-Json -InputObject @($script:Roles[$Name].AllowedTenants) -Compress
                            BlockedTenants = ConvertTo-Json -InputObject @($script:Roles[$Name].BlockedTenants) -Compress
                        }
                    }
                }
            }
        }
    }

    Context 'a group no custom role is scoped to' {
        It 'lets a role scoped to a tenant list add its tenant' {
            $Response = Invoke-EditAs -Role listrole -TenantGroups (New-Selection 'g-ordinary')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Context -eq 'TenantGroupMembers' -and $Entity.GroupId -eq 'g-ordinary' -and $Entity.customerId -eq 't-a' }
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'lets an all-except role add its tenant to a group holding a tenant it is blocked from, writing only its own row' {
            $Response = Invoke-EditAs -Role exceptrole -TenantGroups (New-Selection 'g-ordinary')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.GroupId -eq 'g-ordinary' -and $Entity.customerId -eq 't-a' }
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'lets <Role> remove its tenant from a group it can see' -ForEach @(@{ Role = 'listrole' }, @{ Role = 'exceptrole' }) {
            $script:Members = @((New-Member 'g-ordinary' 't-a'), (New-Member 'g-ordinary' 't-blocked'))

            $Response = Invoke-EditAs -Role $Role -TenantGroups @()

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.GroupId -eq 'g-ordinary' -and $Entity.customerId -eq 't-a' }
        }

        It 'removes only the ordinary group when a save leaves out groups outside the caller''s scope' {
            $script:Members = @((New-Member 'g-ordinary' 't-a'), (New-Member 'g-allowed-scope' 't-a'), (New-Member 'g-feeder' 't-a'))
            $script:VisibleGroupIds = @()

            $Response = Invoke-EditAs -Role listrole -TenantGroups @()

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.GroupId -eq 'g-ordinary' -and $Entity.customerId -eq 't-a' }
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'lets a tenant-list role add its tenant to a group outside its scope and then remove it again' {
            $script:Members = @()
            $script:VisibleGroupIds = @()
            Mock Add-CIPPAzDataTableEntity { if ($Context -eq 'TenantGroupMembers') { $script:Members = @($script:Members; (New-Member $Entity.GroupId $Entity.customerId)) } }
            Mock Remove-CIPPAzDataTableEntity { $Gone = $Entity.RowKey; $script:Members = @($script:Members.Where({ $_.RowKey -ne $Gone })) }

            (Invoke-EditAs -Role listrole -TenantGroups (New-Selection 'g-ordinary')).StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            @($script:Members.RowKey) | Should -Be @('g-ordinary-t-a')

            (Invoke-EditAs -Role listrole -TenantGroups @()).StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            $script:Members.Count | Should -Be 0
        }
    }

    Context 'a group a custom role is scoped to' {
        It 'refuses <Role> adding its tenant to a group in a role''s <List> list and writes nothing' -ForEach @(
            @{ Role = 'listrole'; List = 'allowed'; Group = 'g-allowed-scope' }
            @{ Role = 'listrole'; List = 'blocked'; Group = 'g-blocked-scope' }
            @{ Role = 'exceptrole'; List = 'allowed'; Group = 'g-allowed-scope' }
            @{ Role = 'exceptrole'; List = 'blocked'; Group = 'g-blocked-scope' }
        ) {
            $Response = Invoke-EditAs -Role $Role -TenantGroups (New-Selection $Group)

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -BeLike '*used to scope a custom role*Ask a CIPP administrator*'
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'refuses <Role> removing its tenant from a group in a role''s <List> list and writes nothing' -ForEach @(
            @{ Role = 'listrole'; List = 'allowed'; Group = 'g-allowed-scope' }
            @{ Role = 'exceptrole'; List = 'blocked'; Group = 'g-blocked-scope' }
        ) {
            $script:Members = @(New-Member $Group 't-a')

            $Response = Invoke-EditAs -Role $Role -TenantGroups @()

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'refuses the whole save when one of several changed groups is a role scope' {
            $Response = Invoke-EditAs -Role listrole -TenantGroups (New-Selection 'g-ordinary', 'g-blocked-scope')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -BeLike "*'Blocked scope'*"
            $Response.Body.Results | Should -Not -BeLike "*'Ordinary'*"
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'refuses a static group that a role-scope dynamic group takes its members from' {
            $Response = Invoke-EditAs -Role listrole -TenantGroups (New-Selection 'g-feeder')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'lets a role that names the group change it' {
            $Response = Invoke-EditAs -Role identityrole -TenantGroups (New-Selection 'g-allowed-scope')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.GroupId -eq 'g-allowed-scope' -and $Entity.customerId -eq 't-a' }
        }
    }

    Context 'a tenant the caller does not reach' {
        It 'refuses <Role> editing <Tenant> and writes nothing' -ForEach @(
            @{ Role = 'listrole'; Tenant = 't-b' }
            @{ Role = 'listrole'; Tenant = 't-blocked' }
            @{ Role = 'exceptrole'; Tenant = 't-blocked' }
        ) {
            $Response = Invoke-EditAs -Role $Role -CustomerId $Tenant -TenantGroups (New-Selection 'g-ordinary')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'still refuses <Role> changing a group of <Tenant> when the tenant list was not narrowed' -ForEach @(
            @{ Role = 'listrole'; Tenant = 't-b'; Message = "*don't include b.example*" }
            @{ Role = 'exceptrole'; Tenant = 't-blocked'; Message = "*excludes blocked.example*" }
        ) {
            $script:Members = @(New-Member 'g-ordinary' 't-a')

            $Response = Invoke-EditAs -Role $Role -CustomerId $Tenant -TenantGroups (New-Selection 'g-ordinary') -SkipTenantNarrowing

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -BeLike $Message
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        }
    }

    Context 'the custom roles cannot be read' {
        BeforeEach { $script:RoleTableFails = $true }

        It 'refuses <Role> changing any group and writes nothing' -ForEach @(@{ Role = 'listrole' }, @{ Role = 'exceptrole' }) {
            $Response = Invoke-EditAs -Role $Role -TenantGroups (New-Selection 'g-ordinary')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
            $Response.Body.Results | Should -BeLike '*could not check*'
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'removes nothing the caller cannot see' {
            $script:Members = @(New-Member 'g-ordinary' 't-a')
            $script:VisibleGroupIds = @()

            (Invoke-EditAs -Role listrole -TenantGroups @()).StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        }

        It 'still lets an unrestricted caller save' {
            (Invoke-EditAs -Role admin -TenantGroups (New-Selection 'g-ordinary')).StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly
        }
    }

    Context 'an unrestricted caller' {
        It 'lets <Role> change every static group on any tenant' -ForEach @(@{ Role = 'admin' }, @{ Role = 'editor' }, @{ Role = 'unrestricted' }) {
            $script:Members = @(New-Member 'g-feeder' 't-blocked')

            $Response = Invoke-EditAs -Role $Role -CustomerId 't-blocked' -TenantGroups (New-Selection 'g-ordinary', 'g-allowed-scope', 'g-blocked-scope')

            $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
            Should -Invoke Add-CIPPAzDataTableEntity -Times 3 -Exactly -ParameterFilter { $Entity.customerId -eq 't-blocked' }
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.GroupId -eq 'g-feeder' }
        }
    }
}

Describe 'Get-CippRoleScopeGroupId' {
    BeforeEach {
        Mock Get-CippTable { @{ Context = $TableName } }
        $script:RoleRows = @()
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'CustomRoles' { $script:RoleRows }
                'TenantGroups' { $script:Groups.Where({ $_.GroupType -eq 'dynamic' }) }
            }
        }
    }

    It 'returns an empty list, not null, when no role names a group' {
        $script:RoleRows = @([pscustomobject]@{ RowKey = 'plain'; AllowedTenants = '["AllTenants"]'; BlockedTenants = '["t-blocked"]' })
        $Ids = @(Get-CippRoleScopeGroupId)
        $Ids.Count | Should -Be 0
    }

    It 'returns groups from allowed and blocked lists, and the groups a dynamic one is built from' {
        $script:RoleRows = @(
            [pscustomobject]@{ RowKey = 'one'; AllowedTenants = '[{"type":"Group","value":"g-dynamic"},"t-a"]'; BlockedTenants = '[]' }
            [pscustomobject]@{ RowKey = 'two'; AllowedTenants = '["AllTenants"]'; BlockedTenants = '[{"type":"Group","value":"g-blocked-scope"}]' }
        )
        @(Get-CippRoleScopeGroupId) | Sort-Object | Should -Be @('g-blocked-scope', 'g-dynamic', 'g-feeder')
    }

    It 'throws when a role''s tenant list cannot be read' {
        $script:RoleRows = @([pscustomobject]@{ RowKey = 'broken'; AllowedTenants = '[{"type":'; BlockedTenants = '[]' })
        { Get-CippRoleScopeGroupId } | Should -Throw
    }
}
