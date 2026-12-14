function Get-CIPPAccessRole {
    <#
    .SYNOPSIS
    Get the access role for the current user

    .DESCRIPTION
    Get the access role for the current user

    .PARAMETER TenantID
    The tenant ID to check the access role for

    .EXAMPLE
    Get-CippAccessRole -UserId $UserId

    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding()]
    param($Request, $Headers)

    $Headers = $Request.Headers ?? $Headers

    $User = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json

    if (($User.userRoles | Measure-Object).Count -eq 2 -and $User.userRoles -contains 'authenticated' -and $User.userRoles -contains 'anonymous') {
        $User = Test-CIPPAccessUserRole -User $User
    }
    $Roles = $User.userRoles | Select-Object -Unique

    # Apply role impersonation here so every secondary authorization or visibility check
    # that resolves roles through this function (API client grants, Sherweb, alerts,
    # domain health, ...) sees the impersonated role, consistent with Test-CIPPAccess.
    if (![string]::IsNullOrWhiteSpace($Headers.'x-cipp-impersonate-role') -and $Roles -contains 'superadmin') {
        $Impersonation = Resolve-CippImpersonation -User $User -Request ([pscustomobject]@{ Headers = $Headers })
        return @($Impersonation.User.userRoles)
    }

    return $Roles
}
