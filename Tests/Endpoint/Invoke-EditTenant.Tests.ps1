# Pester tests for Invoke-EditTenant
#
# Tenant group membership changes are gated on the group being static. Groups created
# before dynamic groups shipped have no GroupType property at all, and the table service
# skips property-missing entities in comparison filters - so the static/dynamic split has
# to happen client-side or those groups can never be added or removed from this endpoint
# (CyberDrain/CIPP#389).

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-EditTenant.ps1' -File -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $FunctionPath) { throw 'Could not locate Invoke-EditTenant.ps1 under Modules/' }

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }

    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CippTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force, $OperationType) }
    function Remove-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter, [switch]$TriggerRefresh) }
    function Get-TenantGroups { param($TenantFilter, [switch]$SkipCache) }
    function Get-CippRoleScopeGroupId { }
    function Write-LogMessage { param($headers, $API, $tenant, $TenantId, $message, $Sev) }
    function Assert-CippTenantAccess { param($Request, $TenantFilter) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')

    . $FunctionPath
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')

    $script:CustomerId = 'f0e1d2c3-0000-0000-0000-000000000001'
    $script:StaticGroupId = '11111111-1111-1111-1111-111111111111'
    $script:LegacyGroupId = '22222222-2222-2222-2222-222222222222'
    $script:DynamicGroupId = '33333333-3333-3333-3333-333333333333'

    function New-EditRequest {
        param($TenantGroups, $TenantAlias)
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'EditTenant' }
            Headers = @{ }
            Body    = [pscustomobject]@{
                customerId   = $script:CustomerId
                tenantAlias  = $TenantAlias
                tenantGroups = $TenantGroups
            }
            Query   = [pscustomobject]@{ }
        }
    }
}

Describe 'Invoke-EditTenant tenant groups' {
    BeforeEach {
        $script:GroupEntities = @(
            [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = $script:StaticGroupId; Name = 'Whatever - Do this'; GroupType = 'static' }
            # Legacy group: created before dynamic groups existed, no GroupType property at all
            [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = $script:LegacyGroupId; Name = 'Whatever - Exclude that' }
            [pscustomobject]@{ PartitionKey = 'TenantGroup'; RowKey = $script:DynamicGroupId; Name = 'Whatever - Dynamic'; GroupType = 'dynamic' }
        )
        $script:MemberEntities = @()

        Mock -CommandName Write-LogMessage -MockWith { }
        Mock -CommandName Get-CippTable -MockWith { @{ Context = $TableName } }
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith { }
        Mock -CommandName Remove-CIPPAzDataTableEntity -MockWith { }
        # The caller sees every group the tenant is in unless a test narrows it
        $script:VisibleGroupIds = $null
        $script:RoleScopeGroupIds = @()
        Mock -CommandName Get-TenantGroups -MockWith {
            foreach ($Member in $script:MemberEntities) {
                if ($null -eq $script:VisibleGroupIds -or $script:VisibleGroupIds -contains $Member.GroupId) { [pscustomobject]@{ Id = $Member.GroupId } }
            }
        }
        Mock -CommandName Get-CippRoleScopeGroupId -MockWith { $script:RoleScopeGroupIds }
        Mock -CommandName Assert-CippTenantAccess -MockWith { }
        Mock -CommandName Get-Tenants -MockWith {
            [pscustomobject]@{ PartitionKey = 'Tenants'; RowKey = $script:CustomerId; customerId = $script:CustomerId; defaultDomainName = 'contoso.onmicrosoft.com'; displayName = 'Contoso' }
        }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
            switch ($Context) {
                'TenantGroups' {
                    if ($Filter -like '*GroupType*') {
                        # Emulate table-service semantics: a comparison filter on GroupType
                        # skips entities that do not carry the property at all
                        $script:GroupEntities | Where-Object { $null -ne $_.PSObject.Properties['GroupType'] -and $_.GroupType -ne 'dynamic' }
                    } else {
                        $script:GroupEntities
                    }
                }
                'TenantGroupMembers' {
                    if ($Filter -like "*'$($script:CustomerId)'*") { $script:MemberEntities } else { @() }
                }
                default { @() }
            }
        }
    }

    It 'clears static memberships for an empty selection while preserving dynamic memberships' {
        $script:MemberEntities = @(
            foreach ($GroupId in @($script:StaticGroupId, $script:LegacyGroupId, $script:DynamicGroupId)) {
                [pscustomobject]@{
                    PartitionKey = 'Member'
                    RowKey       = '{0}-{1}' -f $GroupId, $script:CustomerId
                    GroupId      = $GroupId
                    customerId   = $script:CustomerId
                }
            }
        )
        $Request = New-EditRequest -TenantGroups @()

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 2 -Exactly
        foreach ($ExpectedGroupId in @($script:StaticGroupId, $script:LegacyGroupId)) {
            Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
                $Entity.GroupId -eq $ExpectedGroupId
            }
        }
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly -ParameterFilter {
            $Entity.GroupId -eq $script:DynamicGroupId
        }
        Should -Invoke Get-TenantGroups -Times 1 -Exactly -ParameterFilter { $SkipCache -and -not $TenantFilter }
    }

    It 'preserves memberships when tenantGroups is <Selection>' -ForEach @(
        @{ Selection = 'omitted' }
        @{ Selection = 'null' }
    ) {
        $script:MemberEntities = @(
            [pscustomobject]@{
                PartitionKey = 'Member'
                RowKey       = '{0}-{1}' -f $script:StaticGroupId, $script:CustomerId
                GroupId      = $script:StaticGroupId
                customerId   = $script:CustomerId
            }
        )
        $Request = New-EditRequest -TenantGroups $null
        if ($Selection -eq 'omitted') {
            $Request.Body.PSObject.Properties.Remove('tenantGroups')
        }

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'adds membership for a legacy group that has no GroupType property' {
        $Request = New-EditRequest -TenantGroups @(
            [pscustomobject]@{ groupId = $script:StaticGroupId; groupName = 'Whatever - Do this' }
            [pscustomobject]@{ groupId = $script:LegacyGroupId; groupName = 'Whatever - Exclude that' }
        )

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $Entity.GroupId -eq $script:StaticGroupId -and $Entity.customerId -eq $script:CustomerId
        }
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $Entity.GroupId -eq $script:LegacyGroupId -and $Entity.customerId -eq $script:CustomerId
        }
    }

    It 'does not add membership for a dynamic group' {
        $Request = New-EditRequest -TenantGroups @(
            [pscustomobject]@{ groupId = $script:DynamicGroupId; groupName = 'Whatever - Dynamic' }
        )

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'removes a deselected legacy group that has no GroupType property' {
        $script:MemberEntities = @(
            [pscustomobject]@{
                PartitionKey = 'Member'
                RowKey       = '{0}-{1}' -f $script:LegacyGroupId, $script:CustomerId
                GroupId      = $script:LegacyGroupId
                customerId   = $script:CustomerId
            }
        )
        $Request = New-EditRequest -TenantGroups @(
            [pscustomobject]@{ groupId = $script:StaticGroupId; groupName = 'Whatever - Do this' }
        )

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $Entity.GroupId -eq $script:LegacyGroupId
        }
    }

    It 'checks only the tenant when the changed groups scope no custom role' {
        $script:MemberEntities = @(
            [pscustomobject]@{ PartitionKey = 'Member'; RowKey = '{0}-{1}' -f $script:LegacyGroupId, $script:CustomerId; GroupId = $script:LegacyGroupId; customerId = $script:CustomerId }
        )
        $Request = New-EditRequest -TenantGroups @(
            [pscustomobject]@{ groupId = $script:StaticGroupId; groupName = 'Whatever - Do this' }
            [pscustomobject]@{ groupId = $script:LegacyGroupId; groupName = 'Whatever - Exclude that' }
        )

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Assert-CippTenantAccess -Times 1 -Exactly
        Should -Invoke Assert-CippTenantAccess -Times 1 -Exactly -ParameterFilter {
            @($TenantFilter).Count -eq 1 -and $TenantFilter[0] -eq 'contoso.onmicrosoft.com'
        }
    }

    It 'also checks each changed group that scopes a custom role, and only those' {
        $script:RoleScopeGroupIds = @($script:StaticGroupId, $script:LegacyGroupId)
        $script:MemberEntities = @(
            [pscustomobject]@{ PartitionKey = 'Member'; RowKey = '{0}-{1}' -f $script:LegacyGroupId, $script:CustomerId; GroupId = $script:LegacyGroupId; customerId = $script:CustomerId }
        )
        $Request = New-EditRequest -TenantGroups @(
            [pscustomobject]@{ groupId = $script:StaticGroupId; groupName = 'Whatever - Do this' }
            [pscustomobject]@{ groupId = $script:LegacyGroupId; groupName = 'Whatever - Exclude that' }
        )

        $null = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        Should -Invoke Assert-CippTenantAccess -Times 2 -Exactly
        Should -Invoke Assert-CippTenantAccess -Times 1 -Exactly -ParameterFilter {
            @($TenantFilter).Count -eq 1 -and $TenantFilter[0].type -eq 'Group' -and $TenantFilter[0].value -eq $script:StaticGroupId
        }
    }

    It 'leaves a membership alone when the caller cannot see that role-scope group' {
        $script:MemberEntities = @(
            [pscustomobject]@{ PartitionKey = 'Member'; RowKey = '{0}-{1}' -f $script:LegacyGroupId, $script:CustomerId; GroupId = $script:LegacyGroupId; customerId = $script:CustomerId }
        )
        $script:VisibleGroupIds = @()
        $script:RoleScopeGroupIds = @($script:LegacyGroupId)

        $Response = Invoke-EditTenant -Request (New-EditRequest -TenantGroups @()) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke Assert-CippTenantAccess -Times 0 -Exactly
    }

    It 'does not check groups when membership is unchanged' {
        $script:MemberEntities = @(
            [pscustomobject]@{ PartitionKey = 'Member'; RowKey = '{0}-{1}' -f $script:LegacyGroupId, $script:CustomerId; GroupId = $script:LegacyGroupId; customerId = $script:CustomerId }
        )
        $Request = New-EditRequest -TenantGroups @([pscustomobject]@{ groupId = $script:LegacyGroupId; groupName = 'Whatever - Exclude that' })

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Assert-CippTenantAccess -Times 0 -Exactly
    }

    It 'refuses with 403 and changes nothing when the caller cannot access a changed group' {
        $script:RoleScopeGroupIds = @($script:StaticGroupId)
        Mock -CommandName Assert-CippTenantAccess -ParameterFilter { $TenantFilter[0].type -eq 'Group' } -MockWith { throw [System.UnauthorizedAccessException]::new("Your roles don't include the tenant group 'Whatever - Do this'.") }
        $Request = New-EditRequest -TenantGroups @(
            [pscustomobject]@{ groupId = $script:StaticGroupId; groupName = 'Whatever - Do this' }
        )

        $Response = Invoke-EditTenant -Request $Request -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
        $Response.Body.Results | Should -BeLike "*used to scope a custom role*'Whatever - Do this'*"
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    # A whole-row write would put back fields a background refresh changed since the read.
    It 'merges only the display name into the tenant row when setting an alias' {
        $Response = Invoke-EditTenant -Request (New-EditRequest -TenantAlias 'Contoso Ltd') -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $Context -eq 'Tenants' -and $OperationType -eq 'UpsertMerge' -and -not $Force -and
            $Entity.PartitionKey -eq 'Tenants' -and $Entity.RowKey -eq $script:CustomerId -and $Entity.displayName -eq 'Contoso Ltd' -and
            @($Entity.Keys).Count -eq 3
        }
    }
}
