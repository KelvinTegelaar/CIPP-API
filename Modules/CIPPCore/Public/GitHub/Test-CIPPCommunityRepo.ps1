function Test-CIPPCommunityRepo {
    <#
    .SYNOPSIS
        True when a repository (owner/repo) is one of this instance's community repositories.
    .DESCRIPTION
        Matches the stored CommunityRepos rows and the built-in list in Config\CommunityRepos.json,
        which ListCommunityRepos seeds into the table on first use. The name is compared exactly, ignoring case.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$FullName)

    if (-not $FullName) { return $false }
    $Table = Get-CIPPTable -TableName CommunityRepos
    $Stored = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CommunityRepos'"
    $BuiltIn = [System.IO.File]::ReadAllText((Join-Path $env:CIPPRootPath 'Config\CommunityRepos.json')) | ConvertFrom-Json
    foreach ($Repo in @($Stored; $BuiltIn)) {
        if ([string]::Equals($Repo.FullName, $FullName, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}
