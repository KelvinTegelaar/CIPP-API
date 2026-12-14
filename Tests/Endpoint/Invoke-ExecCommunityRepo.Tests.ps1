# Pester tests for community repository add/list hygiene.
#
# The anonymous GitHub fallback answers a missing repository with a null result rather than an
# error. Pins that Add refuses to persist in that case, and that ListCommunityRepos removes the
# nameless rows an older build already wrote (empty RowKey), which the UI cannot delete by Id.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Exec = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecCommunityRepo.ps1' -File | Select-Object -First 1 -ExpandProperty FullName
    $List = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListCommunityRepos.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Update-CIPPAzDataTableEntity { param($Context, $Entity) }
    function Remove-CIPPAzDataTableEntity { param($Context, $Entity) }
    function Remove-AzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Invoke-GitHubApiRequest { param($Path, $Method, $Body, $Accept) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $headers, $LogData) }
    function Push-CIPPTemplateToRepo { param($GUID, $FullName, $Message, $Branch) }
    function Push-CIPPBaselineToRepo { param($GUID, $FullName, $Message, $Branch) }

    . $Exec
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    . $List
}

Describe 'Invoke-ExecCommunityRepo Add' {
    BeforeEach {
        Mock Get-CIPPTable { @{ Context = 'ctx' } }
        Mock Get-CIPPAzDataTableEntity { $null }
        Mock Add-CIPPAzDataTableEntity { }
    }

    It 'refuses to persist when GitHub returns nothing for the repository' {
        Mock Invoke-GitHubApiRequest { $null }
        $Response = Invoke-ExecCommunityRepo -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'ExecCommunityRepo' }
                Headers = @{}
                Body    = [pscustomobject]@{ Action = 'Add'; FullName = 'nobody/missing'; TemplateTypes = @('ConditionalAccess') }
            })
        $Response.Body.Results.state | Should -Be 'error'
        $Response.Body.Results.resultText | Should -Match "'nobody/missing' was not found"
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0
    }

    It 'persists a repository GitHub does know' {
        Mock Invoke-GitHubApiRequest { [pscustomobject]@{ id = 42; name = 'repo'; full_name = 'owner/repo'; html_url = 'https://github.com/owner/repo'; owner = @{ login = 'owner' }; visibility = 'public'; default_branch = 'main'; permissions = @{ push = $false } } }
        $Response = Invoke-ExecCommunityRepo -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'ExecCommunityRepo' }
                Headers = @{}
                Body    = [pscustomobject]@{ Action = 'Add'; FullName = 'owner/repo' }
            })
        $Response.Body.Results.state | Should -Be 'success'
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -ParameterFilter { $Entity.RowKey -eq '42' -and $Entity.FullName -eq 'owner/repo' }
    }
}

Describe 'Invoke-ExecCommunityRepo upload status codes' {
    BeforeEach {
        Mock Get-CIPPTable { @{ Context = 'ctx' } }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ FullName = 'Org/repo'; DefaultBranch = 'main' } }
    }

    It 'returns <Code> for <Action> when <Case>' -ForEach @(
        @{ Action = 'UploadTemplate'; Helper = 'Push-CIPPTemplateToRepo'; Case = 'the template is missing'; Code = 404; Mock = { throw [System.Management.Automation.ItemNotFoundException]::new("Template 'g' not found") } }
        @{ Action = 'UploadBaseline'; Helper = 'Push-CIPPBaselineToRepo'; Case = 'the baseline is missing'; Code = 404; Mock = { throw [System.Management.Automation.ItemNotFoundException]::new("Baseline 'g' not found") } }
        @{ Action = 'UploadTemplate'; Helper = 'Push-CIPPTemplateToRepo'; Case = 'the push does not land'; Code = 500; Mock = { @{ resultText = 'not pushed'; state = 'error' } } }
        @{ Action = 'UploadBaseline'; Helper = 'Push-CIPPBaselineToRepo'; Case = 'GitHub throws'; Code = 500; Mock = { throw 'GitHub API is down' } }
        @{ Action = 'UploadTemplate'; Helper = 'Push-CIPPTemplateToRepo'; Case = 'the push succeeds'; Code = 200; Mock = { @{ resultText = 'uploaded'; state = 'success' } } }
    ) {
        Mock $Helper $Mock
        $Response = Invoke-ExecCommunityRepo -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'ExecCommunityRepo' }
                Headers = @{}
                Body    = [pscustomobject]@{ Action = $Action; FullName = 'Org/repo'; GUID = 'g' }
            })
        $Response.StatusCode | Should -Be $Code
        $Response.Body.Results.state | Should -Be $(if ($Code -eq 200) { 'success' } else { 'error' })
    }
}

Describe 'Invoke-ListCommunityRepos ghost rows' {
    BeforeEach {
        Mock Get-CIPPTable { @{ Context = 'ctx' } }
        Mock Remove-AzDataTableEntity { }
    }

    It 'deletes rows with an empty RowKey and leaves them out of the response' {
        Mock Get-CIPPAzDataTableEntity {
            @(
                [pscustomobject]@{ PartitionKey = 'CommunityRepos'; RowKey = ''; ETag = 'e1'; TemplateTypes = '["ConditionalAccess"]' }
                [pscustomobject]@{ PartitionKey = 'CommunityRepos'; RowKey = '42'; ETag = 'e2'; Name = 'repo'; FullName = 'owner/repo'; URL = 'https://github.com/owner/repo' }
            )
        }
        $Response = Invoke-ListCommunityRepos -Request ([pscustomobject]@{ Query = @{ WriteAccess = $true } })
        Should -Invoke Remove-AzDataTableEntity -Times 1 -ParameterFilter { $Entity.RowKey -eq '' -and $Entity.ETag -eq 'e1' }
        @($Response.Body.Results).Count | Should -Be 1
        $Response.Body.Results[0].Id | Should -Be '42'
    }
}

Describe 'Invoke-ExecCommunityRepo ImportTemplate' {
    BeforeAll {
        function Get-GitHubFileContents { param($FullName, $Path, $Branch) }
        function Get-GitHubFileTree { param($FullName, $Branch) }
        function Import-CommunityTemplate { param($Template, $SHA, $MigrationTable, $LocationData, $Source, $Path, [switch]$Force, [switch]$ManualImport) }
        function Invoke-Import([string]$Path) {
            Invoke-ExecCommunityRepo -Request ([pscustomobject]@{
                    Params  = @{ CIPPEndpoint = 'ExecCommunityRepo' }
                    Headers = @{}
                    Body    = [pscustomobject]@{ Action = 'ImportTemplate'; FullName = 'Org/repo'; Branch = 'main'; Path = $Path }
                })
        }
    }
    BeforeEach {
        Mock Get-CIPPTable { @{ Context = 'ctx' } }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ FullName = 'Org/repo'; DefaultBranch = 'main' } }
        Mock Import-CommunityTemplate { "Created template '$($Template.RowKey)'" }
        Mock Get-GitHubFileContents {
            [pscustomobject]@{ sha = 'sha-ca'; content = (@{ RowKey = 'ca-1'; PartitionKey = 'CATemplate'; JSON = '{"displayName":"Staff web filtering"}' } | ConvertTo-Json) }
        } -ParameterFilter { $Path -eq 'CATemplate/Staff_web_filtering.json' }
    }

    It 'imports the one template file it was given' {
        $Response = Invoke-Import 'CATemplate/Staff_web_filtering.json'
        $Response.StatusCode | Should -Be 200
        Should -Invoke Import-CommunityTemplate -Times 1 -Exactly -ParameterFilter { $Template.RowKey -eq 'ca-1' -and $Path -eq 'CATemplate/Staff_web_filtering.json' }
    }

    It 'marks it as a manual import, so it is not listed as synced' {
        $null = Invoke-Import 'CATemplate/Staff_web_filtering.json'
        Should -Invoke Import-CommunityTemplate -Times 1 -Exactly -ParameterFilter { $ManualImport }
    }
}

Describe 'Invoke-ExecCommunityRepo ImportTemplate with linked templates' {
    BeforeAll {
        function Get-GitHubFileContents { param($FullName, $Path, $Branch) }
        function Get-GitHubFileTree { param($FullName, $Branch) }
        function Import-CommunityTemplate { param($Template, $SHA, $MigrationTable, $LocationData, $Source, $Path, [switch]$Force, [switch]$ManualImport) }
        function New-File([string]$Sha, [hashtable]$Entity) { [pscustomobject]@{ sha = $Sha; content = ($Entity | ConvertTo-Json -Depth 5) } }
        function Invoke-Import([string]$Path) {
            Invoke-ExecCommunityRepo -Request ([pscustomobject]@{
                    Params  = @{ CIPPEndpoint = 'ExecCommunityRepo' }
                    Headers = @{}
                    Body    = [pscustomobject]@{ Action = 'ImportTemplate'; FullName = 'Org/repo'; Branch = 'main'; Path = $Path }
                })
        }
    }
    BeforeEach {
        $script:Imported = [System.Collections.Generic.List[string]]::new()
        Mock Get-CIPPTable { @{ Context = 'ctx' } }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ FullName = 'Org/repo'; DefaultBranch = 'main' } }
        Mock Import-CommunityTemplate { $script:Imported.Add("$($Template.PartitionKey)/$($Template.RowKey)"); "Created template '$($Template.RowKey)'" }
        $Manifest = ConvertTo-Json -Compress -InputObject @(@{ partition = 'GSASecurityProfileTemplate'; guid = 'prof-1'; path = 'GSASecurityProfileTemplate/Staff.json' }, @{ partition = 'GSAFilteringPolicyTemplate'; guid = 'pol-1'; path = 'GSAFilteringPolicyTemplate/Block_risky.json' })
        Mock Get-GitHubFileContents { New-File 'sha-ca' @{ RowKey = 'ca-1'; PartitionKey = 'CATemplate'; JSON = '{"displayName":"Staff web filtering"}'; LinkedTemplates = $Manifest } } -ParameterFilter { $Path -eq 'CATemplate/Staff_web_filtering.json' }
        Mock Get-GitHubFileContents { New-File 'sha-prof' @{ RowKey = 'prof-1'; PartitionKey = 'GSASecurityProfileTemplate'; JSON = '{"name":"Staff"}' } } -ParameterFilter { $Path -eq 'GSASecurityProfileTemplate/Staff.json' }
        Mock Get-GitHubFileContents { New-File 'sha-pol' @{ RowKey = 'pol-1'; PartitionKey = 'GSAFilteringPolicyTemplate'; JSON = '{"name":"Block risky"}' } } -ParameterFilter { $Path -eq 'GSAFilteringPolicyTemplate/Block_risky.json' }
    }

    It 'imports the templates in the manifest first, keeping their files, then the template' {
        $Response = Invoke-Import 'CATemplate/Staff_web_filtering.json'
        @($script:Imported) | Should -Be @('GSASecurityProfileTemplate/prof-1', 'GSAFilteringPolicyTemplate/pol-1', 'CATemplate/ca-1')
        Should -Invoke Import-CommunityTemplate -Times 1 -ParameterFilter { $Template.RowKey -eq 'prof-1' -and $SHA -eq 'sha-prof' -and $Path -eq 'GSASecurityProfileTemplate/Staff.json' -and $Source -eq 'Org/repo' }
        $Response.Body.Results.state | Should -Be 'success'
        $Response.Body.Results.resultText | Should -BeLike '*Imported 2 linked template(s).'
    }

    It 'marks the linked templates as manual imports too' {
        $null = Invoke-Import 'CATemplate/Staff_web_filtering.json'
        Should -Invoke Import-CommunityTemplate -Times 3 -Exactly -ParameterFilter { $ManualImport }
    }

    It 'still imports the template, with a warning, when a linked file is missing' {
        Mock Get-GitHubFileContents { throw 'Not Found' } -ParameterFilter { $Path -eq 'GSAFilteringPolicyTemplate/Block_risky.json' }
        $Response = Invoke-Import 'CATemplate/Staff_web_filtering.json'
        @($script:Imported) | Should -Be @('GSASecurityProfileTemplate/prof-1', 'CATemplate/ca-1')
        $Response.Body.Results.state | Should -Be 'warning'
        $Response.Body.Results.resultText | Should -BeLike '*could not be imported: GSAFilteringPolicyTemplate/Block_risky.json: Not Found'
    }
}

Describe 'Invoke-ExecCommunityRepo repository names, ids and paths' {
    BeforeAll {
        foreach ($Name in 'Get-GitHubFileContents', 'Get-GitHubFileTree', 'Push-GitHubContent') { . (Join-Path $RepoRoot "Modules/CippExtensions/Public/GitHub/$Name.ps1") }
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Private/GitHub/ConvertTo-GitHubUriPath.ps1')
        function Invoke-Action([hashtable]$Body) {
            Invoke-ExecCommunityRepo -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecCommunityRepo' }; Headers = @{}; Body = [pscustomobject]$Body })
        }
    }
    BeforeEach {
        Mock Get-CIPPTable { @{ Context = 'ctx' } }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = '42'; FullName = 'Org/repo'; DefaultBranch = 'main'; ScriptName = 'My test'; Version = 1 } }
        Mock Add-CIPPAzDataTableEntity { }
        Mock Invoke-GitHubApiRequest { }
    }

    It 'answers 400 for <Action> with <Case>' -ForEach @(
        @{ Action = 'Add'; Case = 'a name that is not owner/repo'; Body = @{ FullName = 'x/../../a/b?' } }
        @{ Action = 'Add'; Case = 'an id that is not a number'; Body = @{ Id = '1/../../a' } }
        @{ Action = 'ImportTemplate'; Case = 'a name that is not owner/repo'; Body = @{ FullName = 'o/r/contents/a?x='; Path = 'a.json'; Branch = 'main' } }
        @{ Action = 'ImportTemplate'; Case = 'a path with a .. segment'; Body = @{ FullName = 'Org/repo'; Path = '../readme'; Branch = 'main' } }
        @{ Action = 'ImportScript'; Case = 'a name that is not owner/repo'; Body = @{ FullName = 'x/../../a/b?'; Path = 'CustomTests/a.json'; Branch = 'main' } }
    ) {
        $Response = Invoke-Action (@{ Action = $Action } + $Body)
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results.state | Should -Be 'error'
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
        Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'refuses <Action> with <Case>' -ForEach @(
        @{ Action = 'UploadScript'; Case = 'a name that is not owner/repo'; Body = @{ FullName = 'o/r/a/b?x='; GUID = 'g' } }
        @{ Action = 'Update'; Case = 'an id that is not a number'; Body = @{ Id = '1/../../a' } }
    ) {
        { Invoke-Action (@{ Action = $Action } + $Body) } | Should -Throw -ExceptionType ([System.ArgumentException])
        Should -Invoke Invoke-GitHubApiRequest -Times 0 -Exactly
    }

    It 'adds a repository by its id' {
        Mock Invoke-GitHubApiRequest { [pscustomobject]@{ id = 42; name = 'repo'; full_name = 'owner/repo'; owner = @{ login = 'owner' }; default_branch = 'main'; permissions = @{ push = $false } } }
        $Response = Invoke-Action @{ Action = 'Add'; Id = 42 }
        $Response.StatusCode | Should -Be 200
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly -ParameterFilter { $Path -eq 'repositories/42' }
    }
}
