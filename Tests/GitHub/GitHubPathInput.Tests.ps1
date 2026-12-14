# Every GitHub helper builds its request path from a checked repository name and an escaped file
# path and branch, so a value stays in the part of the path it was written for. The first two
# blocks scan every helper in the GitHub folders, so a new helper is covered without a new test.

BeforeDiscovery {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $HelperFiles = Get-ChildItem -Path (Join-Path $BackendRoot 'Modules/CippExtensions') -Recurse -Filter '*.ps1' | Where-Object { (Split-Path -Leaf $_.DirectoryName) -eq 'GitHub' }
    # Invoke-GitHubApiRequest takes the finished request path, and Search-GitHub's Path is a search term (tested below).
    $Skipped = 'Invoke-GitHubApiRequest', 'Search-GitHub'
    $Helpers = foreach ($File in $HelperFiles) {
        $Ast = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)
        foreach ($Function in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
            if ($Function.Name -in $Skipped) { continue }
            @{ Function = $Function.Name; Parameters = @($Function.Body.ParamBlock.Parameters.Name.VariablePath.UserPath) }
        }
    }
    $NameCases = foreach ($Helper in $Helpers) {
        if ($Helper.Parameters -notcontains 'FullName') { continue }
        foreach ($Value in 'x/../../a/b?', 'o/r/a/b?x=', '../..', 'o/..', 'o/.', './r', 'o/r/extra', 'o/r?', 'o', "o/r`n", 'o r/r') {
            @{ Function = $Helper.Function; Value = $Value }
        }
    }
    $PartCases = foreach ($Helper in $Helpers) {
        foreach ($Parameter in 'Path', 'Branch') {
            if ($Helper.Parameters -notcontains $Parameter) { continue }
            foreach ($Value in '../readme', '../../../../a', 'a/../../b', '..', '.', '..\..\readme', '%2E%2E/readme', 'a/%2e%2e/%2e%2e/b', 'a.json?y=1#', 'main?x=1', 'main&x=1', 'main#x') {
                @{ Function = $Helper.Function; Parameter = $Parameter; Value = $Value }
            }
        }
    }
}

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    foreach ($File in (Get-ChildItem -Path (Join-Path $BackendRoot 'Modules/CippExtensions') -Recurse -Filter '*.ps1' | Where-Object { (Split-Path -Leaf $_.DirectoryName) -eq 'GitHub' })) { . $File.FullName }
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')

    function Get-HelperArgument([string]$Function) {
        $Known = @{ FullName = 'o/r'; Path = 'a.json'; Branch = 'main'; Content = '{}'; Message = 'm' }
        $Arguments = @{}
        foreach ($Name in (Get-Command $Function).Parameters.Keys) { if ($Known.ContainsKey($Name)) { $Arguments[$Name] = $Known[$Name] } }
        $Arguments
    }
    function Get-RequestUri([string]$Path) { [uri]"https://api.github.com/$Path" }
}

Describe 'GitHub helpers and the repository name' {
    BeforeEach {
        Mock Invoke-GitHubApiRequest { }
    }

    It '<Function> refuses <Value>' -ForEach $NameCases {
        $Arguments = Get-HelperArgument $Function
        $Arguments.FullName = $Value
        { & $Function @Arguments } | Should -Throw -ExceptionType ([System.ArgumentException])
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }
}

Describe 'GitHub helpers and the file path and branch' {
    BeforeEach {
        $script:Requests = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GitHubApiRequest { $script:Requests.Add($Path); [pscustomobject]@{ sha = 's'; encoding = 'base64'; content = 'e30=' } }
    }

    It '<Function> keeps <Parameter> <Value> in its own part of the request' -ForEach $PartCases {
        $Arguments = Get-HelperArgument $Function
        $Arguments[$Parameter] = 'ZZMARKZZ'
        $null = & $Function @Arguments
        $Expected = @($script:Requests)
        $script:Requests.Clear()

        $Arguments[$Parameter] = $Value
        $Refused = $false
        try { $null = & $Function @Arguments } catch [System.ArgumentException] { $Refused = $true }

        if ($Refused) {
            $script:Requests.Count | Should -Be 0
        } else {
            $script:Requests.Count | Should -Be $Expected.Count
            for ($i = 0; $i -lt $Expected.Count; $i++) {
                $ExpectedUri = Get-RequestUri $Expected[$i]
                $Uri = Get-RequestUri $script:Requests[$i]
                $Before, $After = $ExpectedUri.AbsolutePath -split 'ZZMARKZZ', 2
                if ($null -eq $After) {
                    $Uri.AbsolutePath | Should -Be $Before
                } else {
                    $Uri.AbsolutePath | Should -BeLike "$Before*$After"
                }
                ($Uri.Query -replace '=[^&]*') | Should -Be ($ExpectedUri.Query -replace '=[^&]*')
                $Uri.Fragment | Should -BeNullOrEmpty
            }
        }
    }

    It '<Function> refuses a <Parameter> with a <Value> segment' -ForEach ($PartCases | Where-Object { $_.Value -in '../readme', 'a/../../b', '..', '.' }) {
        $Arguments = Get-HelperArgument $Function
        $Arguments[$Parameter] = $Value
        { & $Function @Arguments } | Should -Throw -ExceptionType ([System.ArgumentException])
        $script:Requests.Count | Should -Be 0
    }
}

Describe 'GitHub helpers send the same request for real repositories' {
    BeforeDiscovery {
        $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
        $DefaultRepos = foreach ($Repo in (Get-Content -Raw (Join-Path $BackendRoot 'Config/CommunityRepos.json') | ConvertFrom-Json)) { @{ FullName = $Repo.FullName; Branch = $Repo.DefaultBranch } }
    }
    BeforeEach {
        $script:Requests = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GitHubApiRequest { $script:Requests.Add((Get-RequestUri $Path).AbsoluteUri); [pscustomobject]@{ sha = 's'; encoding = 'base64'; content = 'e30=' } }
    }

    It 'reads the built-in repository <FullName>' -ForEach $DefaultRepos {
        $null = Get-GitHubBranch -FullName $FullName
        $null = Get-GitHubFileTree -FullName $FullName -Branch $Branch
        $null = Get-GitHubFileContents -FullName $FullName -Path 'IntuneTemplate/Policy.json' -Branch $Branch
        @($script:Requests) | Should -Be @(
            "https://api.github.com/repos/$FullName/branches"
            "https://api.github.com/repos/$FullName/git/trees/$($Branch)?recursive=1"
            "https://api.github.com/repos/$FullName/contents/IntuneTemplate/Policy.json?ref=$Branch"
        )
    }

    It 'reads <Path> on branch <Branch> of <FullName>' -ForEach @(
        @{ FullName = 'CyberDrain/CIPP-Templates'; Branch = 'main'; Path = 'Folder/ALLOWED COUNTRIES.json'; Url = 'https://api.github.com/repos/CyberDrain/CIPP-Templates/contents/Folder/ALLOWED%20COUNTRIES.json?ref=main' }
        @{ FullName = 'Contoso-MSP/CIPP.Templates_v2'; Branch = 'release/2026.1'; Path = 'CATemplate/Block_legacy.json'; Url = 'https://api.github.com/repos/Contoso-MSP/CIPP.Templates_v2/contents/CATemplate/Block_legacy.json?ref=release/2026.1' }
        @{ FullName = 'contoso_emu/.github'; Branch = 'feature/x'; Path = 'a.json'; Url = 'https://api.github.com/repos/contoso_emu/.github/contents/a.json?ref=feature/x' }
    ) {
        $null = Get-GitHubFileContents -FullName $FullName -Path $Path -Branch $Branch
        @($script:Requests) | Should -Be @($Url)
    }

    It 'lists the files of a branch with a slash in its name' {
        $null = Get-GitHubFileTree -FullName 'Contoso-MSP/CIPP.Templates_v2' -Branch 'release/2026.1'
        @($script:Requests) | Should -Be @('https://api.github.com/repos/Contoso-MSP/CIPP.Templates_v2/git/trees/release/2026.1?recursive=1')
    }

    It 'writes a file to the upload branch, reading its current version first' {
        $null = Push-GitHubContent -FullName 'Contoso-MSP/CIPP.Templates_v2' -Path 'StandardsTemplateV2/My_Template.json' -Branch 'release/2026.1' -Content '{}' -Message 'm'
        @($script:Requests) | Should -Be @(
            'https://api.github.com/repos/Contoso-MSP/CIPP.Templates_v2/contents/StandardsTemplateV2/My_Template.json?ref=release/2026.1'
            'https://api.github.com/repos/Contoso-MSP/CIPP.Templates_v2/contents/StandardsTemplateV2/My_Template.json'
        )
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' -and $Body.branch -eq 'release/2026.1' }
    }

    It 'writes to the default branch when no branch is given' {
        $null = Push-GitHubContent -FullName 'o/r' -Path 'a.json' -Branch '' -Content '{}'
        @($script:Requests) | Should -Be @('https://api.github.com/repos/o/r/contents/a.json?ref=', 'https://api.github.com/repos/o/r/contents/a.json')
    }

    It 'encodes characters that would end the path or the branch' {
        $null = Get-GitHubFileContents -FullName 'o/r' -Path 'Policies/Win (v3.1) #2.json' -Branch 'fix#12'
        @($script:Requests) | Should -Be @('https://api.github.com/repos/o/r/contents/Policies/Win%20%28v3.1%29%20%232.json?ref=fix%2312')
    }
}

Describe 'Search-GitHub' {
    BeforeEach {
        $script:Requests = [System.Collections.Generic.List[uri]]::new()
        Mock Invoke-GitHubApiRequest { $script:Requests.Add((Get-RequestUri $Path)) }
    }

    It 'sends the same search for a plain term' {
        $null = Search-GitHub -SearchTerm 'ALLOWED COUNTRIES' -Repository 'o/r'
        $script:Requests[0].AbsolutePath | Should -Be '/search/code'
        [uri]::UnescapeDataString($script:Requests[0].Query) | Should -Be '?q="ALLOWED COUNTRIES" repo:o/r'
    }

    It 'keeps a term with & and # inside the search text' {
        $null = Search-GitHub -SearchTerm 'a&per_page=1#b' -Repository 'o/r'
        $script:Requests[0].Query | Should -Not -Match '&'
        $script:Requests[0].Fragment | Should -BeNullOrEmpty
        [uri]::UnescapeDataString($script:Requests[0].Query) | Should -Be '?q="a&per_page=1#b" repo:o/r'
    }
}

Describe 'New-GitHubRepo' {
    BeforeEach {
        $script:Requests = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GitHubApiRequest { $script:Requests.Add("$(if ($Method) { $Method } else { 'GET' }) $Path"); if ($Path -eq 'user') { [pscustomobject]@{ login = 'contoso-admin' } } }
    }

    It 'refuses <Org> as an organization' -ForEach @(
        @{ Org = 'x/../../a' }
        @{ Org = '..' }
        @{ Org = 'contoso?x=' }
        @{ Org = 'contoso.msp' }
    ) {
        { New-GitHubRepo -Name 'templates' -Type Org -Org $Org } | Should -Throw -ExceptionType ([System.ArgumentException])
        $script:Requests.Count | Should -Be 0
    }

    It 'looks up, then creates, a repository in an organization' {
        $null = New-GitHubRepo -Name 'cipp-templates' -Type Org -Org 'Contoso-MSP'
        @($script:Requests) | Should -Be @('GET repos/Contoso-MSP/cipp-templates', 'POST orgs/Contoso-MSP/repos')
    }

    It 'creates <Name> without looking it up first' -ForEach @(
        @{ Name = 'My Templates' }
        @{ Name = '..' }
        @{ Name = 'a/../../b' }
    ) {
        $null = New-GitHubRepo -Name $Name
        @($script:Requests) | Should -Be @('GET user', 'POST user/repos')
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Body.name -eq $Name }
    }
}
