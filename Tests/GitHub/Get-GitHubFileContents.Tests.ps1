# The contents API omits the body for files over 1 MB (encoding 'none'); those must be read from the blob.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $BackendRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubFileContents.ps1')
    . (Join-Path $BackendRoot 'Modules/CippExtensions/Private/GitHub/ConvertTo-GitHubUriPath.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')
    function Invoke-GitHubApiRequest { param($Path, $Method) }
    $Json = '{"displayName":"Large CA template"}'
    $Base64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Json))
}

Describe 'Get-GitHubFileContents' {
    It 'decodes inline content for files under 1 MB' {
        Mock Invoke-GitHubApiRequest { [PSCustomObject]@{ name = 'a.json'; path = 'a.json'; sha = 'abc'; size = 10; encoding = 'base64'; content = $Base64 } }

        $File = Get-GitHubFileContents -FullName 'o/r' -Path 'a.json' -Branch 'main'

        $File.content | Should -Be $Json
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly
    }

    It 'reads the blob when the contents API omits a file over 1 MB' {
        Mock Invoke-GitHubApiRequest -ParameterFilter { $Path -like 'repos/o/r/contents/*' } { [PSCustomObject]@{ name = 'big.json'; path = 'big.json'; sha = 'def'; size = 1468271; encoding = 'none'; content = '' } }
        Mock Invoke-GitHubApiRequest -ParameterFilter { $Path -eq 'repos/o/r/git/blobs/def' } { [PSCustomObject]@{ sha = 'def'; size = 1468271; encoding = 'base64'; content = $Base64 } }

        $File = Get-GitHubFileContents -FullName 'o/r' -Path 'big.json' -Branch 'main'

        $File.content | Should -Be $Json
        $File.sha | Should -Be 'def'
        $File.size | Should -Be 1468271
    }

    It 'reads the blob <Sha> from the blob address' -ForEach @(
        @{ Sha = 'de f?x=1#y'; Url = 'https://api.github.com/repos/o/r/git/blobs/de%20f%3Fx%3D1%23y' }
        @{ Sha = 'a/%2E%2E/%2E%2E/b'; Url = 'https://api.github.com/repos/o/r/git/blobs/a/%252E%252E/%252E%252E/b' }
    ) {
        $script:Requests = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GitHubApiRequest { $script:Requests.Add(([uri]"https://api.github.com/$Path").AbsoluteUri); [PSCustomObject]@{ name = 'big.json'; path = 'big.json'; sha = $Sha; size = 1468271; encoding = 'none'; content = $Base64 } }

        $null = Get-GitHubFileContents -FullName 'o/r' -Path 'big.json' -Branch 'main'

        @($script:Requests) | Should -Be @('https://api.github.com/repos/o/r/contents/big.json?ref=main', $Url)
    }
}
