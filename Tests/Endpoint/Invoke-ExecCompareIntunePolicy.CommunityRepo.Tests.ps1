# A community repository source is read only when the repository is in the community repositories list.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $env:CIPPRootPath = $RepoRoot

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$($Exception.Exception.Message)" } }
    function Assert-CippTenantAccess { param($Request, $TenantFilter) }
    function Get-CIPPTable { param($TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter) $script:RepoRows }
    function Compare-CIPPIntuneObject { param($ReferenceObject, $DifferenceObject, $CompareType) }
    function Invoke-GitHubApiRequest { param($Path, $Method) }

    . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubFileContents.ps1')
    . (Join-Path $RepoRoot 'Modules/CippExtensions/Private/GitHub/ConvertTo-GitHubUriPath.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPCommunityRepo.ps1')
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    $Endpoint = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecCompareIntunePolicy.ps1' | Select-Object -First 1 -ExpandProperty FullName
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Endpoint -Raw)))

    function Compare-RepoFile($FullName, $Path) {
        $Source = [pscustomobject]@{ type = 'communityRepo'; fullName = $FullName; branch = 'main'; path = $Path }
        $Body = [pscustomobject]@{ sourceA = $Source; sourceB = $Source }
        Invoke-ExecCompareIntunePolicy -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecCompareIntunePolicy' }; Headers = @{}; Body = $Body })
    }
}

Describe 'ExecCompareIntunePolicy community repository source' {
    BeforeEach {
        $script:RepoRows = [pscustomobject]@{ FullName = 'Org/repo' }
        $File = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"displayName":"Policy","@odata.id":"deviceManagement/deviceConfigurations/1"}'))
        Mock Invoke-GitHubApiRequest { [pscustomobject]@{ name = 'p.json'; path = 'p.json'; sha = 's'; size = 2; encoding = 'base64'; content = $File } }
    }

    It 'compares files from a repository in the list' {
        $Response = Compare-RepoFile 'Org/repo' 'Policies/Win policy.json'
        $Response.StatusCode | Should -Be 200
        Should -Invoke Invoke-GitHubApiRequest -Times 2 -Exactly -ParameterFilter { ([uri]"https://api.github.com/$Path").AbsoluteUri -eq 'https://api.github.com/repos/Org/repo/contents/Policies/Win%20policy.json?ref=main' }
    }

    It 'answers 404 for a repository that is not in the list' {
        $Response = Compare-RepoFile 'Other/unlisted' 'a.json'
        $Response.StatusCode | Should -Be 404
        $Response.Body | Should -BeLike "*'Other/unlisted' is not in the community repositories list*"
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'compares files from a built-in repository before the list is seeded' {
        $script:RepoRows = $null
        $Response = Compare-RepoFile 'CyberDrain/CIPP-Templates' 'CATemplate/a.json'
        $Response.StatusCode | Should -Be 200
        Should -Invoke Invoke-GitHubApiRequest -Times 2 -Exactly -ParameterFilter { $Path -eq 'repos/CyberDrain/CIPP-Templates/contents/CATemplate/a.json?ref=main' }
    }

    It 'answers 404 for a repository that is not built in before the list is seeded' {
        $script:RepoRows = $null
        $Response = Compare-RepoFile 'Org/repo' 'a.json'
        $Response.StatusCode | Should -Be 404
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'answers 404 when the stored name has <Case>' -ForEach @(
        @{ Case = 'an invisible character added'; Stored = "Org/repo$([char]0x200B)" }
        @{ Case = 'a trailing space'; Stored = 'Org/repo ' }
    ) {
        $script:RepoRows = [pscustomobject]@{ FullName = $Stored }
        $Response = Compare-RepoFile 'Org/repo' 'a.json'
        $Response.StatusCode | Should -Be 404
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'answers 404 for a listed name with an invisible character added' {
        $Response = Compare-RepoFile "Org/repo$([char]0x200B)" 'a.json'
        $Response.StatusCode | Should -Be 404
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'compares files when the name differs from the stored name only by case' {
        $Response = Compare-RepoFile 'org/REPO' 'a.json'
        $Response.StatusCode | Should -Be 200
        Should -Invoke Invoke-GitHubApiRequest -Times 2 -Exactly -ParameterFilter { $Path -eq 'repos/org/REPO/contents/a.json?ref=main' }
    }

    It 'answers 404 for a file that is not in the repository' {
        Mock Invoke-GitHubApiRequest { }
        $Response = Compare-RepoFile 'Org/repo' 'missing.json'
        $Response.StatusCode | Should -Be 404
    }

    It 'answers 400 for a path with a .. segment' {
        $Response = Compare-RepoFile 'Org/repo' '../readme'
        $Response.StatusCode | Should -Be 400
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }
}
