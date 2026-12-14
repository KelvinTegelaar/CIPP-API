function Get-GitHubBranch {
    <#
    .SYNOPSIS
        Get GitHub Branch
    .DESCRIPTION
        Get GitHub Branch
    .
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FullName,
        [string]$Branch
    )

    if (-not (Test-CIPPRepoSource -Source $FullName)) { throw [System.ArgumentException]::new("'$FullName' is not a GitHub repository (owner/repo).") }
    $Path = "repos/$FullName/branches"
    if (-not $Branch) { return Invoke-GitHubApiRequest -Path $Path -Method GET }
    Invoke-GitHubApiRequest -Path "$Path/$(ConvertTo-GitHubUriPath -Path $Branch)" -FunctionAppPath "$Path/$Branch" -Method GET
}
