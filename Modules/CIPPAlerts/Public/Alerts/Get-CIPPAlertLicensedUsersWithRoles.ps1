function Get-CIPPAlertLicensedUsersWithRoles {
    <#
    .FUNCTIONALITY
        Entrypoint
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $false)]
        [Alias('input')]
        $InputValue,
        $TenantFilter
    )

    try {
        $RoleMemberIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $DirectoryRoles = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/directoryRoles?`$expand=members" -tenantid $TenantFilter
        foreach ($Role in $DirectoryRoles) {
            foreach ($Member in $Role.members) {
                if ($Member.id) { $null = $RoleMemberIds.Add([string]$Member.id) }
            }
        }

        $Users = @{}
        $LicensesByUser = @{}
        if ($RoleMemberIds.Count -gt 0) {
            # AlertMode leaves out every licence excluded in Settings, so a user holding only excluded licences never appears
            foreach ($License in Get-CIPPLicenseOverview -TenantFilter $TenantFilter -AlertMode) {
                foreach ($User in $License.AssignedUsers) {
                    if (-not $RoleMemberIds.Contains($User.id)) { continue }
                    if (-not $LicensesByUser.ContainsKey($User.id)) {
                        $Users[$User.id] = $User
                        $LicensesByUser[$User.id] = [System.Collections.Generic.List[object]]::new()
                    }
                    $LicensesByUser[$User.id].Add([PSCustomObject]@{ skuId = $License.skuId })
                }
            }
        }

        $UsersToAlertOn = foreach ($UserId in $Users.Keys) {
            [PSCustomObject]@{
                userPrincipalName = $Users[$UserId].userPrincipalName
                assignedLicenses  = @($LicensesByUser[$UserId])
                displayName       = $Users[$UserId].displayName
            }
        }

        if (-not $UsersToAlertOn) {
            Write-Information "No licensed users with roles found for tenant $TenantFilter"
        }
        Write-AlertTrace -cmdletName $MyInvocation.MyCommand -tenantFilter $TenantFilter -data $UsersToAlertOn
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'Alerts' -tenant $TenantFilter -message "Licensed Users With Roles Alert Error occurred: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
    }
}
