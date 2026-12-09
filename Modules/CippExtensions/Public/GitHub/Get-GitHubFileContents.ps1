function Get-GitHubFileContents {
    [CmdletBinding()]
    param (
        [Parameter(ValueFromPipelineByPropertyName = $true, Mandatory = $true)]
        $FullName,

        [Parameter(ValueFromPipelineByPropertyName = $true, Mandatory = $true)]
        $Path,

        [Parameter(ValueFromPipelineByPropertyName = $true, Mandatory = $true)]
        $Branch
    )

    process {
        if (-not (Test-CIPPRepoSource -Source $FullName)) { throw [System.ArgumentException]::new("'$FullName' is not a GitHub repository (owner/repo).") }
        $FunctionAppPath = "repos/$($FullName)/contents/$($Path)?ref=$($Branch)"
        $Path = "repos/$($FullName)/contents/$(ConvertTo-GitHubUriPath -Path $Path)?ref=$(ConvertTo-GitHubUriPath -Path $Branch)"
        #Write-Information $Path
        $File = Invoke-GitHubApiRequest -Path $Path -FunctionAppPath $FunctionAppPath -Method GET
        # The contents API omits the body of files over 1 MB; the blob API returns them up to 100 MB
        if ($File.encoding -eq 'none') {
            $File.content = (Invoke-GitHubApiRequest -Path "repos/$($FullName)/git/blobs/$(ConvertTo-GitHubUriPath -Path $File.sha)" -FunctionAppPath "repos/$($FullName)/git/blobs/$($File.sha)" -Method GET).content
        }
        if ($null -eq $File.content) { throw [System.Management.Automation.ItemNotFoundException]::new("The file was not found in '$FullName' on branch '$Branch'.") }
        $content = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($File.content))
        #If the first character is a BOM, remove it
        if ($content[0] -eq [char]65279) { $content = $content.Substring(1) }
        return [PSCustomObject]@{
            name    = $File.name
            path    = $File.path
            content = $content
            sha     = $File.sha
            size    = $File.size
        }
    }
}
