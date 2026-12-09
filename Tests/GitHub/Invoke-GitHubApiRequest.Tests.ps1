# A request goes to api.github.com with the configured token, and to the shared service without one
# or after GitHub rejects the token. The shared service is handed each path as it was written;
# only the address CIPP itself calls is escaped.

BeforeDiscovery {
    $Routes = @(
        @{ Route = 'with a token'; Config = '{"GitHub":{"Enabled":true}}' }
        @{ Route = 'without a token'; Config = '{"GitHub":{"Enabled":false}}' }
    )
    $Api = 'https://api.github.com'
    $Requests = @(
        @{
            Function = 'Get-GitHubFileContents'; Case = 'a file name with a space'
            Arguments = @{ FullName = 'o/r'; Path = 'Folder/ALLOWED COUNTRIES.json'; Branch = 'main' }
            Shared = @('GET repos/o/r/contents/Folder/ALLOWED COUNTRIES.json?ref=main')
            Token = @("GET $Api/repos/o/r/contents/Folder/ALLOWED%20COUNTRIES.json?ref=main")
        }
        @{
            Function = 'Get-GitHubFileContents'; Case = 'a file name with ( ) & +'
            Arguments = @{ FullName = 'o/r'; Path = 'IntuneTemplate/Win (v3.1) policy & more+1.json'; Branch = 'main' }
            Shared = @('GET repos/o/r/contents/IntuneTemplate/Win (v3.1) policy & more+1.json?ref=main')
            Token = @("GET $Api/repos/o/r/contents/IntuneTemplate/Win%20%28v3.1%29%20policy%20%26%20more%2B1.json?ref=main")
        }
        @{
            Function = 'Get-GitHubFileContents'; Case = 'a file name and a branch with %'
            Arguments = @{ FullName = 'o/r'; Path = '100% done.json'; Branch = 'a%2Eb' }
            Shared = @('GET repos/o/r/contents/100% done.json?ref=a%2Eb')
            Token = @("GET $Api/repos/o/r/contents/100%25%20done.json?ref=a%252Eb")
        }
        @{
            Function = 'Get-GitHubFileContents'; Case = 'a nested path on a branch with a slash'
            Arguments = @{ FullName = 'o/r'; Path = 'nested/dir one/deep file.json'; Branch = 'release/2026.1' }
            Shared = @('GET repos/o/r/contents/nested/dir one/deep file.json?ref=release/2026.1')
            Token = @("GET $Api/repos/o/r/contents/nested/dir%20one/deep%20file.json?ref=release/2026.1")
        }
        @{
            Function = 'Get-GitHubFileTree'; Case = 'a branch with a slash'
            Arguments = @{ FullName = 'o/r'; Branch = 'release/2026.1' }
            Shared = @('GET repos/o/r/git/trees/release/2026.1?recursive=1')
            Token = @("GET $Api/repos/o/r/git/trees/release/2026.1?recursive=1")
        }
        @{
            Function = 'Get-GitHubFileTree'; Case = 'a branch with a space'
            Arguments = @{ FullName = 'o/r'; Branch = 'my branch' }
            Shared = @('GET repos/o/r/git/trees/my branch?recursive=1')
            Token = @("GET $Api/repos/o/r/git/trees/my%20branch?recursive=1")
        }
        @{
            Function = 'Get-GitHubBranch'; Case = 'the branch list'
            Arguments = @{ FullName = 'o/r' }
            Shared = @('GET repos/o/r/branches')
            Token = @("GET $Api/repos/o/r/branches")
        }
        @{
            Function = 'Get-GitHubBranch'; Case = 'one branch with a slash'
            Arguments = @{ FullName = 'o/r'; Branch = 'release/2026.1' }
            Shared = @('GET repos/o/r/branches/release/2026.1')
            Token = @("GET $Api/repos/o/r/branches/release/2026.1")
        }
        @{
            Function = 'Get-GitHubBranch'; Case = 'one branch with a space and %'
            Arguments = @{ FullName = 'o/r'; Branch = '50%off now' }
            Shared = @('GET repos/o/r/branches/50%off now')
            Token = @("GET $Api/repos/o/r/branches/50%25off%20now")
        }
        @{
            Function = 'Search-GitHub'; Case = 'the search text'
            Arguments = @{ SearchTerm = 'ALLOWED COUNTRIES'; Repository = 'o/r' }
            Shared = @('GET search/code?q="ALLOWED COUNTRIES" repo:o/r')
            Token = @("GET $Api/search/code?q=%22ALLOWED%20COUNTRIES%22%20repo%3Ao%2Fr")
        }
        @{
            Function = 'Search-GitHub'; Case = 'search text with & and #'
            Arguments = @{ SearchTerm = 'a&b#c'; Repository = 'o/r' }
            Shared = @('GET search/code?q="a&b#c" repo:o/r')
            Token = @("GET $Api/search/code?q=%22a%26b%23c%22%20repo%3Ao%2Fr")
        }
        @{
            Function = 'Push-GitHubContent'; Case = 'a file name with a space and ( ) & +'
            Arguments = @{ FullName = 'o/r'; Path = 'StandardsTemplateV2/My Template (v2) & more+1.json'; Branch = 'release/2026.1'; Content = '{}'; Message = 'm' }
            Shared = @(
                'GET repos/o/r/contents/StandardsTemplateV2/My Template (v2) & more+1.json?ref=release/2026.1'
                'PUT repos/o/r/contents/StandardsTemplateV2/My Template (v2) & more+1.json'
            )
            Token = @(
                "GET $Api/repos/o/r/contents/StandardsTemplateV2/My%20Template%20%28v2%29%20%26%20more%2B1.json?ref=release/2026.1"
                "PUT $Api/repos/o/r/contents/StandardsTemplateV2/My%20Template%20%28v2%29%20%26%20more%2B1.json"
            )
        }
    )
    $SharedRefusals = @(
        @{ Function = 'Get-GitHubFileContents'; Case = 'a path with encoded .. segments'; Arguments = @{ FullName = 'o/r'; Path = '%2E%2E/%2e%2e/%2E%2E/%2E%2E/x/y/contents/z.json'; Branch = 'main' } }
        @{ Function = 'Get-GitHubFileContents'; Case = 'a path with an encoded . segment'; Arguments = @{ FullName = 'o/r'; Path = 'a/%2E/b.json'; Branch = 'main' } }
        @{ Function = 'Get-GitHubFileContents'; Case = 'a path with .. between backslashes'; Arguments = @{ FullName = 'o/r'; Path = 'a\..\..\..\..\x\y\contents\z.json'; Branch = 'main' } }
        @{ Function = 'Get-GitHubFileContents'; Case = 'a branch with an encoded .. segment'; Arguments = @{ FullName = 'o/r'; Path = 'a.json'; Branch = 'main/%2E%2E/x' } }
    )
    $Refusals = @(
        @{ Function = 'Get-GitHubFileContents'; Case = 'a repository name with extra parts'; Arguments = @{ FullName = 'o/r/contents/a.json?x='; Path = 'a.json'; Branch = 'main' } }
        @{ Function = 'Get-GitHubFileContents'; Case = 'a path with a .. segment'; Arguments = @{ FullName = 'o/r'; Path = '../readme'; Branch = 'main' } }
        @{ Function = 'Get-GitHubFileContents'; Case = 'a branch with a .. segment'; Arguments = @{ FullName = 'o/r'; Path = 'a.json'; Branch = 'main/../../x' } }
        @{ Function = 'Get-GitHubFileTree'; Case = 'a repository name with extra parts'; Arguments = @{ FullName = 'x/../../a/b?'; Branch = 'main' } }
        @{ Function = 'Get-GitHubFileTree'; Case = 'a branch with a .. segment'; Arguments = @{ FullName = 'o/r'; Branch = 'main/../../../a/b' } }
        @{ Function = 'Get-GitHubBranch'; Case = 'a repository name with extra parts'; Arguments = @{ FullName = 'x/../../a/b?' } }
        @{ Function = 'Get-GitHubBranch'; Case = 'a branch with a .. segment'; Arguments = @{ FullName = 'o/r'; Branch = '../../a' } }
        @{ Function = 'Push-GitHubContent'; Case = 'a repository name with extra parts'; Arguments = @{ FullName = 'o/r/a/b?x='; Path = 'a.json'; Branch = 'main'; Content = '{}' } }
        @{ Function = 'Push-GitHubContent'; Case = 'a path with a . segment'; Arguments = @{ FullName = 'o/r'; Path = 'a/./b.json'; Branch = 'main'; Content = '{}' } }
        @{ Function = 'New-GitHubRepo'; Case = 'an organization name with extra parts'; Arguments = @{ Name = 'templates'; Type = 'Org'; Org = '../user' } }
    )
}

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function Get-CIPPTable { param($TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity {
        param($Context, $Filter)
        switch ($Context) {
            'Extensionsconfig' { $script:ExtensionRow }
            'templates' { [pscustomobject]@{ RowKey = 'guid-1'; PartitionKey = 'StandardsTemplateV2'; JSON = '{"templateName":"My Template"}' } }
        }
    }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [string]$OperationType) }
    function Get-ExtensionAPIKey { param($Extension) 'configured-token' }
    function Write-LogMessage { param($API, $tenant, $Sev, $message) }
    foreach ($File in (Get-ChildItem -Path (Join-Path $BackendRoot 'Modules/CippExtensions') -Recurse -Filter '*.ps1' | Where-Object { (Split-Path -Leaf $_.DirectoryName) -eq 'GitHub' })) { . $File.FullName }
    foreach ($Name in 'GitHub/Test-CIPPRepoSource', 'GitHub/Push-CIPPTemplateToRepo', 'GitHub/Get-CIPPTemplateContentHash', 'Get-CIPPTemplateLink', 'ConvertTo-CIPPODataFilterValue') { . (Join-Path $BackendRoot "Modules/CIPPCore/Public/$Name.ps1") }

    $script:SharedService = 'https://cippy.azurewebsites.net/api/ExecGitHubAction'
    function Add-SentRequest($Uri, $Method, $Body) {
        if ($Uri.OriginalString -eq $script:SharedService) {
            $Call = $Body | ConvertFrom-Json
            $Call.Action | Should -Be 'ApiCall'
            $script:Sent.Add("$($Call.Method) $($Call.Path)")
        } else {
            $script:Sent.Add("$("$Method".ToUpper()) $($Uri.AbsoluteUri)")
        }
    }
}

Describe 'Invoke-GitHubApiRequest without the GitHub integration' {
    BeforeEach {
        $script:ExtensionRow = [pscustomobject]@{ config = '{"GitHub":{"Enabled":false}}' }
        $script:Sent = [System.Collections.Generic.List[string]]::new()
        $script:Answer = { [pscustomobject]@{ sha = 'current'; encoding = 'base64'; content = 'e30=' } }
        Mock Invoke-RestMethod { Add-SentRequest $Uri $Method $Body; [pscustomobject]@{ Results = (& $script:Answer) } }
    }

    It '<Function> hands the shared service nothing for <Case>' -ForEach $SharedRefusals {
        { & $Function @Arguments } | Should -Throw -ExceptionType ([System.ArgumentException])
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It 'hands <Function> to the shared service as written for <Case>' -ForEach $Requests {
        $null = & $Function @Arguments
        @($script:Sent) | Should -BeExactly $Shared
        Should -Invoke Invoke-RestMethod -Times $Shared.Count -Exactly -ParameterFilter { $Uri.OriginalString -eq $script:SharedService -and $Method -eq 'POST' }
    }

    It 'hands the blob id of a file over 1 MB to the shared service as written' {
        $script:Answer = { [pscustomobject]@{ sha = 'de f'; encoding = 'none'; content = 'e30=' } }
        $null = Get-GitHubFileContents -FullName 'o/r' -Path 'big file.json' -Branch 'main'
        @($script:Sent) | Should -BeExactly @('GET repos/o/r/contents/big file.json?ref=main', 'GET repos/o/r/git/blobs/de f')
    }

    It 'hands a <_> request to the shared service' -ForEach @('PUT', 'POST') {
        $null = Invoke-GitHubApiRequest -Path 'repos/Org/repo/contents/a.json' -Method $_ -Body @{ content = 'e30=' }
        @($script:Sent) | Should -BeExactly @("$_ repos/Org/repo/contents/a.json")
    }

    It 'hands a write to the shared service when no extension settings are stored' {
        $script:ExtensionRow = $null
        $null = Invoke-GitHubApiRequest -Path 'user/repos' -Method POST -Body @{ name = 'templates' }
        @($script:Sent) | Should -BeExactly @('POST user/repos')
    }

    It 'still reads through the shared service' {
        $Result = Invoke-GitHubApiRequest -Path 'repos/CyberDrain/CIPP-Templates/branches'
        $Result.sha | Should -Be 'current'
        @($script:Sent) | Should -BeExactly @('GET repos/CyberDrain/CIPP-Templates/branches')
    }

    It 'hands a template saved to a repository to the shared service' {
        $null = Push-CIPPTemplateToRepo -GUID 'guid-1' -FullName 'Org/repo' -Branch 'main'
        @($script:Sent) | Should -BeExactly @(
            'GET repos/Org/repo/contents/StandardsTemplateV2/My_Template.json?ref=main'
            'PUT repos/Org/repo/contents/StandardsTemplateV2/My_Template.json'
        )
    }

    It 'reports a file the shared service has no answer for as not found' {
        Mock Invoke-RestMethod { [pscustomobject]@{ Results = $null } }
        { Get-GitHubFileContents -FullName 'Org/repo' -Path 'missing.json' -Branch 'main' } | Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException]) -ExpectedMessage "*not found in 'Org/repo' on branch 'main'*"
    }
}

Describe 'Invoke-GitHubApiRequest with the GitHub integration' {
    BeforeEach {
        $script:ExtensionRow = [pscustomobject]@{ config = '{"GitHub":{"Enabled":true}}' }
        $script:Sent = [System.Collections.Generic.List[string]]::new()
        $script:Answer = { [pscustomobject]@{ sha = 'current'; encoding = 'base64'; content = 'e30=' } }
        Mock Invoke-RestMethod { Add-SentRequest $Uri $Method $Body; & $script:Answer }
    }

    It 'sends <Function> to GitHub escaped for <Case>' -ForEach $Requests {
        $null = & $Function @Arguments
        @($script:Sent) | Should -BeExactly $Token
        Should -Invoke Invoke-RestMethod -Times $Token.Count -Exactly -ParameterFilter { $Headers.Authorization -eq 'Bearer configured-token' }
    }

    It 'sends the blob id of a file over 1 MB to GitHub escaped' {
        $script:Answer = { [pscustomobject]@{ sha = 'de f'; encoding = 'none'; content = 'e30=' } }
        $null = Get-GitHubFileContents -FullName 'o/r' -Path 'big file.json' -Branch 'main'
        @($script:Sent) | Should -BeExactly @('GET https://api.github.com/repos/o/r/contents/big%20file.json?ref=main', 'GET https://api.github.com/repos/o/r/git/blobs/de%20f')
    }

    It 'hands a read to the shared service as written after GitHub rejects the token' {
        Mock Invoke-RestMethod -ParameterFilter { $Uri.OriginalString -ne $script:SharedService } {
            Add-SentRequest $Uri $Method $Body
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 401 (Unauthorized).', [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::Unauthorized))
        }
        Mock Invoke-RestMethod -ParameterFilter { $Uri.OriginalString -eq $script:SharedService } { Add-SentRequest $Uri $Method $Body; [pscustomobject]@{ Results = (& $script:Answer) } }
        $null = Get-GitHubFileContents -FullName 'o/r' -Path 'Folder/ALLOWED COUNTRIES (v2).json' -Branch 'my branch'
        @($script:Sent) | Should -BeExactly @(
            'GET https://api.github.com/repos/o/r/contents/Folder/ALLOWED%20COUNTRIES%20%28v2%29.json?ref=my%20branch'
            'GET repos/o/r/contents/Folder/ALLOWED COUNTRIES (v2).json?ref=my branch'
        )
    }

    It 'takes the method, the path and the body in that order' {
        $null = Invoke-GitHubApiRequest PUT 'repos/Org/repo/contents/a.json' @{ content = 'e30=' }
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://api.github.com/repos/Org/repo/contents/a.json' -and $Method -eq 'PUT' -and ($Body | ConvertFrom-Json).content -eq 'e30='
        }
    }

    It 'sends <Case> to GitHub escaped and does not hand it on after GitHub rejects the token' -ForEach $SharedRefusals {
        Mock Invoke-RestMethod -ParameterFilter { $Uri.OriginalString -ne $script:SharedService } {
            Add-SentRequest $Uri $Method $Body
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 401 (Unauthorized).', [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::Unauthorized))
        }
        { & $Function @Arguments } | Should -Throw -ExceptionType ([System.ArgumentException])
        $script:Sent.Count | Should -Be 1
        $script:Sent[0] | Should -Not -Match '%2E|\\|/\.\.?/'
        $script:Sent[0] | Should -BeLike 'GET https://api.github.com/repos/o/r/contents/*'
    }

    It 'sends a write to GitHub with the configured token' {
        $null = Invoke-GitHubApiRequest -Path 'repos/Org/repo/contents/a.json' -Method PUT -Body @{ content = 'e30=' }
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -eq 'https://api.github.com/repos/Org/repo/contents/a.json' -and $Method -eq 'PUT' -and $Headers.Authorization -eq 'Bearer configured-token'
        }
    }

    It 'reports a file GitHub answers 404 for as not found' {
        Mock Invoke-RestMethod { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 404 (Not Found).', [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::NotFound)) }
        { Get-GitHubFileContents -FullName 'Org/repo' -Path 'missing.json' -Branch 'main' } | Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException]) -ExpectedMessage '*404 (Not Found)*'
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly
    }

    It 'reports a GitHub server error as a failure, not as not found' {
        Mock Invoke-RestMethod { throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 500 (Internal Server Error).', [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::InternalServerError)) }
        $Failure = try { Get-GitHubFileContents -FullName 'Org/repo' -Path 'a.json' -Branch 'main' } catch { $_ }
        $Failure.Exception.Message | Should -BeLike '*500 (Internal Server Error)*'
        $Failure.Exception | Should -Not -BeOfType ([System.Management.Automation.ItemNotFoundException])
    }
}

Describe 'GitHub helpers refuse a value <Route>' -ForEach $Routes {
    BeforeEach {
        $script:ExtensionRow = [pscustomobject]@{ config = $Config }
        $script:Sent = [System.Collections.Generic.List[string]]::new()
        $script:Answer = { [pscustomobject]@{ sha = 'current'; encoding = 'base64'; content = 'e30=' } }
        Mock Invoke-RestMethod { Add-SentRequest $Uri $Method $Body; [pscustomobject]@{ Results = (& $script:Answer) } }
    }

    It '<Function> sends nothing for <Case>' -ForEach $Refusals {
        { & $Function @Arguments } | Should -Throw -ExceptionType ([System.ArgumentException])
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It 'Get-GitHubFileContents stops at a blob id with a .. segment' {
        Mock Invoke-RestMethod { Add-SentRequest $Uri $Method $Body; $File = [pscustomobject]@{ sha = 'abc/../../../a/b'; encoding = 'none'; content = '' }; if ($Uri.OriginalString -eq $script:SharedService) { [pscustomobject]@{ Results = $File } } else { $File } }
        { Get-GitHubFileContents -FullName 'o/r' -Path 'big.json' -Branch 'main' } | Should -Throw -ExceptionType ([System.ArgumentException])
        $script:Sent.Count | Should -Be 1
        $script:Sent[0] | Should -BeLike '*contents/big.json?ref=main'
    }
}
