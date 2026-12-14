# Pester tests for the status an inline template import returns when it fails.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$($Exception.Exception.Message)" } }
    function Import-CommunityTemplate { param($Template, $SHA, $Source, [switch]$Force) }

    $Endpoint = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecGitHubAction.ps1' | Select-Object -First 1 -ExpandProperty FullName
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Endpoint -Raw)))

    function Invoke-Import {
        $Body = [pscustomobject]@{ Action = 'ImportTemplate'; Template = [pscustomobject]@{ PartitionKey = 'StandardsTemplateV2'; RowKey = 'r1'; JSON = '{}' }; SHA = 'x'; Source = 'test' }
        Invoke-ExecGitHubAction -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecGitHubAction' }; Headers = @{}; Query = [pscustomobject]@{}; Body = $Body })
    }
}

Describe 'ExecGitHubAction ImportTemplate' {
    It 'answers 403 when the import is refused for the caller' {
        Mock Import-CommunityTemplate { throw [System.UnauthorizedAccessException]::new("Your role can't update this template.") }
        $Response = Invoke-Import
        $Response.StatusCode | Should -Be 403
        $Response.Body.Results.resultText | Should -BeLike "*can't update this template*"
    }

    It 'answers 500 when the import fails for another reason' {
        Mock Import-CommunityTemplate { throw 'storage unavailable' }
        (Invoke-Import).StatusCode | Should -Be 500
    }

    It 'answers 200 when the import succeeds' {
        Mock Import-CommunityTemplate { "Created template 'r1'." }
        (Invoke-Import).StatusCode | Should -Be 200
    }
}

Describe 'ExecGitHubAction repository and organization names' {
    BeforeAll {
        foreach ($Name in 'Get-GitHubBranch', 'Get-GitHubFileTree', 'Get-GitHubFileContents', 'New-GitHubRepo') { . (Join-Path $RepoRoot "Modules/CippExtensions/Public/GitHub/$Name.ps1") }
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Private/GitHub/ConvertTo-GitHubUriPath.ps1')
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')
        . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
        function Invoke-GitHubApiRequest { param($Path, $Method, $Body) }
        function Invoke-Action([hashtable]$Query) {
            Invoke-ExecGitHubAction -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecGitHubAction' }; Headers = @{}; Query = [pscustomobject]$Query; Body = [pscustomobject]@{} })
        }
    }
    BeforeEach {
        Mock Invoke-GitHubApiRequest { }
    }

    It 'refuses <Action> for a name that is not owner/repo' -ForEach @(
        @{ Action = 'GetBranches' }
        @{ Action = 'GetFileTree' }
        @{ Action = 'GetFileContents' }
    ) {
        $Query = @{ Action = $Action; FullName = 'x/../../a/b?' }
        if ($Action -ne 'GetBranches') { $Query.Branch = 'main' }
        if ($Action -eq 'GetFileContents') { $Query.Path = 'a.json' }
        { Invoke-Action $Query } | Should -Throw -ExceptionType ([System.ArgumentException])
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'lists the branches of a repository' {
        $null = Invoke-Action @{ Action = 'GetBranches'; FullName = 'Org/repo' }
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly -ParameterFilter { $Path -eq 'repos/Org/repo/branches' }
    }

    It 'answers 400 when the organization for a new repository is not an organization name' {
        $Response = Invoke-Action @{ Action = 'CreateRepo'; Type = 'Org'; Org = 'x/../../a'; Name = 'templates' }
        $Response.StatusCode | Should -Be 400
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }
}
