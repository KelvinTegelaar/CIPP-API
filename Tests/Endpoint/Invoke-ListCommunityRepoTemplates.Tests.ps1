# Pester tests for the Imported / Update available badges in Invoke-ListCommunityRepoTemplates.
# A template is matched to its repo file by SHA, then by name. A template renamed in CIPP loses the
# name match, so once the repo file changes it would look like it was never imported. The repo path
# stored at import time (SourcePath) survives a rename.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $env:CIPPRootPath = $RepoRoot
    $script:RepoRow = [pscustomobject]@{ Name = 'repo'; FullName = 'Org/repo'; DefaultBranch = 'main'; TemplateTypes = '["IntuneTemplate"]' }

    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CippTable { param($TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity {
        param($Context, $Filter)
        switch ($Context) {
            'CommunityRepos' { $script:RepoRow }
            'templates' { $script:Rows }
        }
    }
    function Get-GitHubFileTree {
        param($FullName, $Branch)
        [pscustomobject]@{ tree = @(
                [pscustomobject]@{ path = 'IntuneTemplate/OIB_policy.json'; sha = 'new-sha'; size = 1 }
                [pscustomobject]@{ path = 'Config/NamedLocations/All Compliant Network locations.json'; sha = 'loc-sha'; size = 1 }
            ) }
    }
    function Invoke-GitHubApiRequest { param($Path) }
    function Get-GitHubBranch { param($FullName, $Branch) }
    function Get-CippBulkStatusCode { param($Total, $Failed) 200 }
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tools/GitHub/Invoke-ListCommunityRepoTemplates.ps1')

    function Get-CatalogItem {
        $Response = Invoke-ListCommunityRepoTemplates -Request ([pscustomobject]@{ Query = @{} })
        @($Response.Body.Results)[0]
    }
    function New-Row($Name, $Sha, $SourcePath) {
        [pscustomobject]@{ PartitionKey = 'IntuneTemplate'; Source = 'Org/repo'; SHA = $Sha; SourcePath = $SourcePath; JSON = (@{ Displayname = $Name } | ConvertTo-Json -Compress) }
    }
}

Describe 'Invoke-ListCommunityRepoTemplates import badges' {
    It 'shows Imported for a template whose SHA matches the repo file' {
        $script:Rows = @(New-Row 'OIB policy' 'new-sha' 'IntuneTemplate/OIB_policy.json')
        $Item = Get-CatalogItem
        $Item.Imported | Should -BeTrue
        $Item.UpdateAvailable | Should -BeFalse
    }

    It 'shows Update available for a renamed template once the repo file changes' {
        $script:Rows = @(New-Row 'My renamed policy' 'old-sha' 'IntuneTemplate/OIB_policy.json')
        $Item = Get-CatalogItem
        $Item.Imported | Should -BeTrue
        $Item.UpdateAvailable | Should -BeTrue
    }

    It 'still matches by name when the row has no stored repo path' {
        $script:Rows = @(New-Row 'OIB policy' 'old-sha' $null)
        $Item = Get-CatalogItem
        $Item.Imported | Should -BeTrue
        $Item.UpdateAvailable | Should -BeTrue
    }

    It 'shows not imported when neither SHA, path nor name match' {
        $script:Rows = @(New-Row 'Something else' 'old-sha' 'IntuneTemplate/Other.json')
        (Get-CatalogItem).Imported | Should -BeFalse
    }

    It 'does not list named location files as templates' {
        $script:Rows = @()
        $Response = Invoke-ListCommunityRepoTemplates -Request ([pscustomobject]@{ Query = @{} })
        @($Response.Body.Results.Path) | Should -Be @('IntuneTemplate/OIB_policy.json')
    }
}

Describe 'Invoke-ListCommunityRepoTemplates built-in repo types' {
    It 'types a built-in repo from config when its row predates TemplateTypes' {
        $script:Rows = @()
        $script:RepoRow = [pscustomobject]@{ Name = 'ConditionalAccessBaseline'; FullName = 'j0eyv/ConditionalAccessBaseline'; DefaultBranch = 'main' }
        function Get-GitHubFileTree { [pscustomobject]@{ tree = @([pscustomobject]@{ path = 'Policies/CA000-Global-BlockLegacyAuth.json'; sha = 'a'; size = 1 }) } }
        $Item = Get-CatalogItem
        $Item.Type | Should -Be 'CATemplate'
    }
}

Describe 'Invoke-ListCommunityRepoTemplates file preview' {
    BeforeAll {
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubFileContents.ps1')
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Private/GitHub/ConvertTo-GitHubUriPath.ps1')
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPCommunityRepo.ps1')
        . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
        function Get-Preview($FullName, $Path) {
            Invoke-ListCommunityRepoTemplates -Request ([pscustomobject]@{ Query = @{ FullName = $FullName; Path = $Path; Branch = 'main' } })
        }
    }
    BeforeEach {
        $script:RepoRow = [pscustomobject]@{ Name = 'repo'; FullName = 'Org/repo'; DefaultBranch = 'main'; TemplateTypes = '["IntuneTemplate"]' }
        Mock Invoke-GitHubApiRequest { [pscustomobject]@{ name = 'p.json'; path = 'p.json'; sha = 's'; size = 2; encoding = 'base64'; content = 'e30=' } }
    }

    It 'returns a file from a repository in the list' {
        $Response = Get-Preview 'Org/repo' 'IntuneTemplate/OIB policy.json'
        [int]$Response.StatusCode | Should -Be 200
        $Response.Body.Results.content | Should -Be '{}'
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly -ParameterFilter { ([uri]"https://api.github.com/$Path").AbsoluteUri -eq 'https://api.github.com/repos/Org/repo/contents/IntuneTemplate/OIB%20policy.json?ref=main' }
    }

    It 'returns a file from a built-in repository before the list is seeded' {
        $script:RepoRow = $null
        $Response = Get-Preview 'CyberDrain/CIPP-Templates' 'CATemplate/a.json'
        [int]$Response.StatusCode | Should -Be 200
    }

    It 'answers 404 for a repository that is not in the list' {
        $Response = Get-Preview 'Other/unlisted' 'a.json'
        [int]$Response.StatusCode | Should -Be 404
        $Response.Body.Results[0].resultText | Should -BeLike "*'Other/unlisted' is not in the community repositories list*"
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'answers 404 for a file that is not in the repository' {
        Mock Invoke-GitHubApiRequest { }
        $Response = Get-Preview 'Org/repo' 'missing.json'
        [int]$Response.StatusCode | Should -Be 404
        $Response.Body.Results[0].resultText | Should -BeLike "*not found in 'Org/repo' on branch 'main'*"
    }

    It 'answers 400 for the path <_>' -ForEach @('../readme', 'a/../../b') {
        $Response = Get-Preview 'Org/repo' $_
        [int]$Response.StatusCode | Should -Be 400
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'answers 404 for a listed name with an invisible character added' {
        $Response = Get-Preview "Org/repo$([char]0x200B)" 'a.json'
        [int]$Response.StatusCode | Should -Be 404
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'answers 404 when the stored name has <Case>' -ForEach @(
        @{ Case = 'an invisible character added'; Stored = "Org/repo$([char]0x200B)" }
        @{ Case = 'a trailing space'; Stored = 'Org/repo ' }
    ) {
        $script:RepoRow = [pscustomobject]@{ Name = 'repo'; FullName = $Stored; DefaultBranch = 'main' }
        $Response = Get-Preview 'Org/repo' 'a.json'
        [int]$Response.StatusCode | Should -Be 404
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'returns a file when the name differs from the stored name only by case' {
        $Response = Get-Preview 'org/REPO' 'a.json'
        [int]$Response.StatusCode | Should -Be 200
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly -ParameterFilter { $Path -eq 'repos/org/REPO/contents/a.json?ref=main' }
    }

    It 'lists no files for a stored repository whose name is not owner/repo' {
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubFileTree.ps1')
        $script:RepoRow = [pscustomobject]@{ Name = 'repo'; FullName = 'x/../../a'; DefaultBranch = 'main' }
        $script:Rows = @()
        $Response = Invoke-ListCommunityRepoTemplates -Request ([pscustomobject]@{ Query = @{} })
        @($Response.Body.Results).Count | Should -Be 0
        $Response.Body.Metadata.Warnings | Should -BeLike '*is not a GitHub repository*'
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }
}

Describe 'Invoke-ListCommunityRepoTemplates catalogue requests' {
    BeforeAll {
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubFileTree.ps1')
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubBranch.ps1')
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Private/GitHub/ConvertTo-GitHubUriPath.ps1')
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')
    }
    BeforeEach {
        $script:Rows = @()
        $script:Requests = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GitHubApiRequest { $script:Requests.Add(([uri]"https://api.github.com/$Path").AbsoluteUri) }
    }

    It 'reads the file list and the latest commit of the stored branch <Branch>' -ForEach @(
        @{ Branch = 'main'; Encoded = 'main' }
        @{ Branch = 'release/1.0'; Encoded = 'release/1.0' }
        @{ Branch = 'my branch'; Encoded = 'my%20branch' }
        @{ Branch = 'main/%2E%2E/%2E%2E/%2E%2E/%2E%2E/%2E%2E/a/b'; Encoded = 'main/%252E%252E/%252E%252E/%252E%252E/%252E%252E/%252E%252E/a/b' }
    ) {
        $script:RepoRow = [pscustomobject]@{ Name = 'repo'; FullName = 'Org/repo'; DefaultBranch = $Branch; TemplateTypes = '["IntuneTemplate"]' }
        $null = Invoke-ListCommunityRepoTemplates -Request ([pscustomobject]@{ Query = @{} })
        @($script:Requests) | Should -Be @(
            "https://api.github.com/repos/Org/repo/git/trees/$($Encoded)?recursive=1"
            "https://api.github.com/repos/Org/repo/branches/$Encoded"
        )
    }
}
