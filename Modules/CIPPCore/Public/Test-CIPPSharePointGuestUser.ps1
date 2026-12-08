function Test-CIPPSharePointGuestUser {
    <#
    .SYNOPSIS
        Returns $true when a SharePoint user/principal or claims login name represents a guest/external identity.
    .DESCRIPTION
        Checks SharePoint's guest flags (IsShareByEmailGuestUser, IsEmailAuthenticationGuestUser)
        and claims login markers (#ext#, urn%3aspo%3aguest, urn:spo:guest).
    .FUNCTIONALITY
        Internal
    .PARAMETER User
        A SharePoint user or principal object with optional IsShareByEmailGuestUser,
        IsEmailAuthenticationGuestUser, and LoginName properties.
    .PARAMETER LoginName
        A raw SharePoint or Graph claims login name string.
    #>
    [CmdletBinding(DefaultParameterSetName = 'User')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'User')]
        [AllowNull()]
        $User,

        [Parameter(Mandatory, ParameterSetName = 'LoginName')]
        [AllowEmptyString()]
        [string]$LoginName
    )

    if ($PSCmdlet.ParameterSetName -eq 'LoginName') {
        return ($LoginName -match '#ext#|urn%3aspo%3aguest|urn:spo:guest')
    }

    if ($null -eq $User) { return $false }

    [bool]$User.IsShareByEmailGuestUser -or
    [bool]$User.IsEmailAuthenticationGuestUser -or
    ([string]$User.LoginName -match '#ext#|urn%3aspo%3aguest|urn:spo:guest')
}
