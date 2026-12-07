# ListTenantGroups tells the frontend which groups the caller may change a single tenant's membership of
# (MembershipLocked per group) and whether the caller may manage groups at all (CanManageGroups).

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListTenantGroups.ps1' -File)[0].FullName

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-TenantGroups { [CmdletBinding()] param($GroupId, [switch]$SkipCache) }
    function Test-CippAllTenantsBlocked { [CmdletBinding()] param([string[]]$Roles, [switch]$TenantGroups) }
    function Get-CIPPFeatureFlag { [CmdletBinding()] param($Id) }
    function Test-CIPPAccess { param($Request, [switch]$GroupList, [switch]$TenantList) }
    function Get-CippTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($Context, $Filter, $Property) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Get-CippRoleScopeGroupId.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Get-CippTenantGroupStub.ps1')

    . $FunctionPath

    function script:Get-GroupBody {
        param([hashtable]$Query = @{})
        (Invoke-ListTenantGroups -Request ([pscustomobject]@{ Query = [pscustomobject]$Query; Body = $null; Headers = @{} }) -TriggerMetadata $null).Body
    }
}

Describe 'Invoke-ListTenantGroups membership access' {
    BeforeEach {
        # Group lists per endpoint, as Test-CIPPAccess -GroupList answers them
        $script:GroupLists = @{ ExecTenantGroup = @(); EditTenant = @() }
        Mock Get-TenantGroups {
            [pscustomobject]@{ Id = 'g-ordinary'; Name = 'Ordinary'; GroupType = 'static' }
            [pscustomobject]@{ Id = 'g-scope'; Name = 'Scope'; GroupType = 'static' }
            [pscustomobject]@{ Id = 'g-held'; Name = 'Held'; GroupType = 'static' }
        }
        Mock Get-CIPPFeatureFlag { [pscustomobject]@{ Id = 'TenantGroupSelector'; Enabled = $true } }
        Mock Test-CippAllTenantsBlocked { $false }
        Mock Test-CIPPAccess { if ($TenantList) { $script:EditableTenants } else { $script:GroupLists[$Request.Params.CIPPEndpoint] } }
        $script:EditableTenants = @('t-a')
        Mock Get-CippRoleScopeGroupId { 'g-scope', 'g-held' }
    }

    It 'locks nothing and reads no roles for a caller with every group' {
        $script:GroupLists = @{ ExecTenantGroup = @('AllGroups'); EditTenant = @('AllGroups') }
        $Body = Get-GroupBody
        $Body.CanManageGroups | Should -BeTrue
        @($Body.Results.MembershipLocked) | Should -Be @($false, $false, $false)
        Should -Invoke Get-CippRoleScopeGroupId -Times 0 -Exactly
    }

    It 'locks only the role-scope groups the caller''s roles do not name, with one role lookup' {
        $script:GroupLists = @{ ExecTenantGroup = @(); EditTenant = @('g-held') }
        $Body = Get-GroupBody
        $Body.CanManageGroups | Should -BeFalse
        $Locked = @{}
        foreach ($Group in $Body.Results) { $Locked[$Group.Id] = $Group.MembershipLocked }
        $Locked['g-ordinary'] | Should -BeFalse
        $Locked['g-scope'] | Should -BeTrue
        $Locked['g-held'] | Should -BeFalse
        Should -Invoke Get-CippRoleScopeGroupId -Times 1 -Exactly
    }

    It 'locks every group for a restricted caller when the roles cannot be read' {
        Mock Get-CippRoleScopeGroupId { throw 'table unavailable' }
        @((Get-GroupBody).Results.MembershipLocked) | Should -Be @($true, $true, $true)
    }

    It 'locks role-scope groups and denies managing when the access check itself fails' {
        Mock Test-CIPPAccess { throw 'denied' }
        $Body = Get-GroupBody
        $Body.CanManageGroups | Should -BeFalse
        @($Body.Results.MembershipLocked) | Should -Be @($false, $true, $true)
    }

    It 'adds nothing to the tenant selector list' {
        $Body = Get-GroupBody @{ TenantSelector = 'true' }
        $Body.ContainsKey('CanManageGroups') | Should -BeFalse
        $Body.Results[0].PSObject.Properties['MembershipLocked'] | Should -BeNullOrEmpty
        Should -Invoke Test-CIPPAccess -Times 0 -Exactly
        Should -Invoke Get-CippRoleScopeGroupId -Times 0 -Exactly
    }
}

# The Edit Tenant picker asks with MembershipPicker=true. A caller who can edit a tenant then also gets, by name
# only, the static groups outside its scope that no custom role is scoped to.
Describe 'Invoke-ListTenantGroups membership picker' {
    BeforeEach {
        $script:GroupLists = @{ ExecTenantGroup = @(); EditTenant = @('g-held') }
        $script:EditableTenants = @('t-a')
        $script:RoleTableFails = $false
        # What a role scoped to a tenant list sees: only the group its role names
        Mock Get-TenantGroups {
            if (-not $GroupId -or $GroupId -eq 'g-held') {
                [pscustomobject]@{ Id = 'g-held'; Name = 'Held'; Description = 'Named by the role'; GroupType = 'static'; Members = @(@{ customerId = 't-a' }) }
            }
        }
        Mock Get-CIPPFeatureFlag { [pscustomobject]@{ Id = 'TenantGroupSelector'; Enabled = $true } }
        Mock Test-CippAllTenantsBlocked { $false }
        Mock Test-CIPPAccess { if ($TenantList) { $script:EditableTenants } else { $script:GroupLists[$Request.Params.CIPPEndpoint] } }
        Mock Get-CippTable { @{ Context = $TableName } }
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'CustomRoles' {
                    if ($script:RoleTableFails) { Write-Error 'The table service is unavailable' -ErrorAction $ErrorActionPreference; return }
                    [pscustomobject]@{ RowKey = 'holder'; AllowedTenants = '[{"type":"Group","value":"g-held"},{"type":"Group","value":"g-dynamic-scope"}]'; BlockedTenants = '[{"type":"Group","value":"g-scope"}]' }
                }
                'TenantGroups' {
                    $All = @(
                        [pscustomobject]@{ RowKey = 'g-held'; Name = 'Held'; Description = 'Named by the role'; GroupType = 'static' }
                        [pscustomobject]@{ RowKey = 'g-ordinary'; Name = 'Ordinary'; Description = 'Internal note'; GroupType = 'static'; DynamicRules = '[]' }
                        [pscustomobject]@{ RowKey = 'g-legacy'; Name = 'Legacy'; Description = 'No group type' }
                        [pscustomobject]@{ RowKey = 'g-scope'; Name = 'Scope'; GroupType = 'static' }
                        [pscustomobject]@{ RowKey = 'g-feeder'; Name = 'Feeder'; GroupType = 'static' }
                        [pscustomobject]@{ RowKey = 'g-dynamic'; Name = 'Dynamic'; GroupType = 'dynamic'; DynamicRules = '[]' }
                        [pscustomobject]@{ RowKey = 'g-dynamic-scope'; Name = 'Dynamic scope'; GroupType = 'dynamic'; DynamicRules = '[{"property":"tenantGroupMember","operator":"in","value":[{"value":"g-feeder"}]}]' }
                    )
                    if ($Filter -like "*GroupType eq 'dynamic'*") { $All.Where({ $_.GroupType -eq 'dynamic' }) } else { $All }
                }
            }
        }
    }

    It 'adds the ordinary static groups with four fields and nothing else' {
        $Results = @((Get-GroupBody @{ MembershipPicker = 'true' }).Results)
        @($Results.Id) | Should -Be @('g-held', 'g-ordinary', 'g-legacy')
        foreach ($Stub in $Results.Where({ $_.Id -ne 'g-held' })) {
            @($Stub.PSObject.Properties.Name) | Should -Be @('Id', 'Name', 'GroupType', 'MembershipLocked')
            $Stub.GroupType | Should -Be 'static'
            $Stub.MembershipLocked | Should -BeFalse
        }
    }

    It 'never adds a dynamic group, a role-scope group or a group feeding a role-scope dynamic group' {
        $Ids = @((Get-GroupBody @{ MembershipPicker = 'true' }).Results.Id)
        foreach ($Hidden in 'g-scope', 'g-feeder', 'g-dynamic', 'g-dynamic-scope') { $Ids | Should -Not -Contain $Hidden }
    }

    It 'adds nothing when the custom roles cannot be read' {
        $script:RoleTableFails = $true
        @((Get-GroupBody @{ MembershipPicker = 'true' }).Results.Id) | Should -Be @('g-held')
    }

    It 'adds nothing for a caller who cannot edit any tenant' {
        $script:EditableTenants = @()
        @((Get-GroupBody @{ MembershipPicker = 'true' }).Results.Id) | Should -Be @('g-held')
    }

    It 'adds nothing when the caller''s edit access cannot be worked out' {
        Mock Test-CIPPAccess { throw 'denied' }
        @((Get-GroupBody @{ MembershipPicker = 'true' }).Results.Id) | Should -Be @('g-held')
    }

    It 'is unchanged without the flag' {
        @((Get-GroupBody).Results.Id) | Should -Be @('g-held')
        Should -Invoke Get-CIPPAzDataTableEntity -Times 0 -Exactly -ParameterFilter { $Context -eq 'TenantGroups' -and $Filter -notlike '*dynamic*' }
    }

    It 'adds nothing to <Case>' -ForEach @(
        @{ Case = 'a single-group lookup'; Query = @{ MembershipPicker = 'true'; groupId = 'g-ordinary' }; Expected = 0 }
        @{ Case = 'the tenant selector list'; Query = @{ MembershipPicker = 'true'; TenantSelector = 'true' }; Expected = 1 }
    ) {
        @((Get-GroupBody $Query).Results).Count | Should -Be $Expected
    }

    It 'keeps usage off the added groups' {
        Mock Get-CIPPAzDataTableEntity { } -ParameterFilter { $Context -notin 'CustomRoles', 'TenantGroups' }
        $Results = @((Get-GroupBody @{ MembershipPicker = 'true'; includeUsage = 'true' }).Results)
        $Results.Where({ $_.Id -eq 'g-held' })[0].PSObject.Properties['Usage'] | Should -Not -BeNullOrEmpty
        @($Results.Where({ $_.Id -eq 'g-ordinary' })[0].PSObject.Properties.Name) | Should -Be @('Id', 'Name', 'GroupType', 'MembershipLocked')
    }
}
