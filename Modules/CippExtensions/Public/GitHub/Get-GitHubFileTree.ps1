function Get-GitHubFileTree {
    <#
    .SYNOPSIS
        Get GitHub File Tree
    .DESCRIPTION
        Get GitHub File Tree
    .
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FullName,
        [Parameter(Mandatory = $true)]
        [string]$Branch
    )

    if (-not (Test-CIPPRepoSource -Source $FullName)) { throw [System.ArgumentException]::new("'$FullName' is not a GitHub repository (owner/repo).") }
    Invoke-GitHubApiRequest -Path "repos/$FullName/git/trees/$(ConvertTo-GitHubUriPath -Path $Branch)?recursive=1" -FunctionAppPath "repos/$FullName/git/trees/$($Branch)?recursive=1" -Method GET
}
