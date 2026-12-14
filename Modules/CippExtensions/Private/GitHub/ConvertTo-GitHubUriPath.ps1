function ConvertTo-GitHubUriPath {
    <#
    .SYNOPSIS
        Escapes a repository file path or a branch name for use in a GitHub API path.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Path)

    $Segments = foreach ($Segment in $Path.Split('/')) {
        if ($Segment -in '.', '..') {
            throw [System.ArgumentException]::new("'$Path' is not a valid file path or branch name.")
        }
        [uri]::EscapeDataString($Segment)
    }
    $Segments -join '/'
}
