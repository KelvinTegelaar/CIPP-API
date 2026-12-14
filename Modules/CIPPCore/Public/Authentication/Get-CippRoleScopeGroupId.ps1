function Get-CippRoleScopeGroupId {
    <#
    .SYNOPSIS
        Ids of the tenant groups whose membership decides which tenants a custom role reaches.

    .DESCRIPTION
        A group named in any custom role's AllowedTenants or BlockedTenants, plus every group a
        dynamic group in that set builds its membership from. Adding a tenant to one of these, or
        removing it, changes who can reach that tenant.

        Throws when the roles or groups cannot be read. Callers must then treat every group as one of these.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    $Ids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    # A failed table read is a non-terminating error unless stopped, and would read as 'no role uses a group'
    $RolesTable = Get-CippTable -tablename 'CustomRoles'
    foreach ($Role in @(Get-CIPPAzDataTableEntity @RolesTable -Property PartitionKey, RowKey, AllowedTenants, BlockedTenants -ErrorAction Stop)) {
        foreach ($Json in @($Role.AllowedTenants, $Role.BlockedTenants)) {
            if ([string]::IsNullOrWhiteSpace($Json)) { continue }
            foreach ($Item in @($Json | ConvertFrom-Json -ErrorAction Stop)) {
                if ($Item -isnot [string] -and $Item.type -eq 'Group' -and $Item.value) { $null = $Ids.Add("$($Item.value)") }
            }
        }
    }

    if ($Ids.Count -gt 0) {
        $GroupTable = Get-CippTable -tablename 'TenantGroups'
        $DynamicGroups = @(Get-CIPPAzDataTableEntity @GroupTable -Filter "PartitionKey eq 'TenantGroup' and GroupType eq 'dynamic'" -Property PartitionKey, RowKey, DynamicRules -ErrorAction Stop)
        do {
            $Before = $Ids.Count
            foreach ($Group in $DynamicGroups) {
                if (-not $Ids.Contains("$($Group.RowKey)") -or [string]::IsNullOrWhiteSpace($Group.DynamicRules)) { continue }
                foreach ($Rule in @($Group.DynamicRules | ConvertFrom-Json -ErrorAction Stop)) {
                    if ($Rule.property -ne 'tenantGroupMember') { continue }
                    foreach ($Id in @($Rule.value.value)) {
                        if ($Id) { $null = $Ids.Add("$Id") }
                    }
                }
            }
        } while ($Ids.Count -gt $Before)
    }

    return @($Ids)
}
