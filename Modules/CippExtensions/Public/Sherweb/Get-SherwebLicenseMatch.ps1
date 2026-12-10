function Get-SherwebLicenseMatch {
    <#
    .SYNOPSIS
        Returns the license overview rows whose Microsoft 365 licence name matches a Sherweb product name.
    .DESCRIPTION
        Exact name first, then a contains match either way. Callers treat anything but exactly one row as no match.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [string]$ProductName,
        $LicenseOverview
    )

    $Matched = @($LicenseOverview | Where-Object { $_.License -eq $ProductName })
    if ($Matched.Count -eq 0) {
        $Matched = @($LicenseOverview | Where-Object { $_.License -and ($_.License -like "*$ProductName*" -or $ProductName -like "*$($_.License)*") })
    }
    return $Matched
}
