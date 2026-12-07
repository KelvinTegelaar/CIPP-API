function Get-CippTenantGroupStub {
    <#
    .SYNOPSIS
        Name-only entries for the static tenant groups no custom role is scoped to.

    .DESCRIPTION
        Read outside the request scope, for callers who may add one of their tenants to such a group
        without being able to see the group. Never returns dynamic groups or the groups from
        Get-CippRoleScopeGroupId, and carries no members, description or rules.

        Throws when the roles or groups cannot be read. Callers must then show nothing extra.

    .PARAMETER CustomerId
        Only the groups this tenant is a member of.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [string]$CustomerId
    )

    $RoleScopeGroupIds = @(Get-CippRoleScopeGroupId)

    $GroupTable = Get-CippTable -tablename 'TenantGroups'
    $Groups = @(Get-CIPPAzDataTableEntity @GroupTable -Filter "PartitionKey eq 'TenantGroup'" -Property PartitionKey, RowKey, Name, GroupType -ErrorAction Stop)

    $MemberOf = $null
    if ($CustomerId) {
        $MembersTable = Get-CippTable -tablename 'TenantGroupMembers'
        $MemberOf = @(foreach ($Member in @(Get-CIPPAzDataTableEntity @MembersTable -Filter "PartitionKey eq 'Member' and customerId eq '$(ConvertTo-CIPPODataFilterValue -Value $CustomerId)'" -Property PartitionKey, RowKey, GroupId -ErrorAction Stop)) { $Member.GroupId })
    }

    foreach ($Group in $Groups) {
        if (-not $Group.RowKey -or $Group.GroupType -eq 'dynamic' -or $RoleScopeGroupIds -contains $Group.RowKey) { continue }
        if ($null -ne $MemberOf -and $MemberOf -notcontains $Group.RowKey) { continue }
        [PSCustomObject]@{ Id = $Group.RowKey; Name = $Group.Name; GroupType = 'static' }
    }
}
