# A repository library imports only from a community repository registered with the instance. The check sits where
# the run reads the repository, so it also holds for a task stored before the scheduler asked for it at save.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($TableName, $Filter, $Property) if ($TableName -eq 'CommunityRepos') { $script:StoredRepos } }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Write-LogMessage { param($API, $tenant, $message, $sev) }
    function Get-GitHubFileTree { param($FullName, $Branch) }
    function Get-GitHubFileContents { param($FullName, $Branch, $Path) }
    function Import-CommunityTemplate { param($Template, $SHA, $MigrationTable, $LocationData, $Source, $Path) }
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPCommunityRepo.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/New-CIPPTemplateRun.ps1')

    $script:SavedRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $BackendRoot

    # The settings as the scheduler hands a stored task's parameters to the command.
    function Get-StoredLibrarySettings {
        param($FullName)
        @{ ca = $false; templateRepo = @{ value = $FullName; label = $FullName; addedFields = @{ branch = 'main' } }; templateRepoBranch = @{ value = 'main'; label = 'main' }; policyTemplates = $true } |
            ConvertTo-Json -Depth 5 | ConvertFrom-Json -AsHashtable
    }
}

AfterAll {
    $env:CIPPRootPath = $script:SavedRootPath
}

Describe 'New-CIPPTemplateRun repository library' {
    BeforeEach {
        $script:StoredRepos = @([pscustomobject]@{ PartitionKey = 'CommunityRepos'; RowKey = '42'; FullName = 'Contoso/Our-Templates' })

        Mock Write-LogMessage { }
        Mock Get-GitHubFileTree { [pscustomobject]@{ tree = @([pscustomobject]@{ path = 'IntuneTemplate/Baseline.json'; sha = 'sha-1' }) } }
        Mock Get-GitHubFileContents { [pscustomobject]@{ content = '{"RowKey":"tpl-1","PartitionKey":"IntuneTemplate","JSON":"{}"}' } }
        Mock Import-CommunityTemplate { "Created template '$($Template.RowKey)' from source '$Source'." }
    }

    It 'imports from <Case>' -ForEach @(
        @{ Case = 'a repository added on the Catalog page'; FullName = 'Contoso/Our-Templates' }
        @{ Case = 'a built-in repository'; FullName = 'CyberDrain/CIPP-Templates' }
    ) {
        $Results = New-CIPPTemplateRun -TemplateSettings (Get-StoredLibrarySettings -FullName $FullName) -TenantFilter 'No tenant'

        $Results | Should -Contain "Created template 'tpl-1' from source '$FullName'."
        Should -Invoke Import-CommunityTemplate -Times 1 -Exactly -ParameterFilter { $Template.RowKey -eq 'tpl-1' -and $SHA -eq 'sha-1' -and $Source -eq $FullName -and $Path -eq 'IntuneTemplate/Baseline.json' }
    }

    It 'imports from a built-in repository before the repository table holds any row' {
        $script:StoredRepos = $null

        $null = New-CIPPTemplateRun -TemplateSettings (Get-StoredLibrarySettings -FullName 'CyberDrain/CIPP-Templates') -TenantFilter 'No tenant'

        Should -Invoke Import-CommunityTemplate -Times 1 -Exactly
    }

    It 'imports nothing for a stored library whose repository is not registered' {
        $Results = New-CIPPTemplateRun -TemplateSettings (Get-StoredLibrarySettings -FullName 'someone/their-templates') -TenantFilter 'a.example'

        "$Results" | Should -Match "^Failed to get data from community repo someone/their-templates\. .*Catalog page"
        Should -Invoke Get-GitHubFileTree -Times 0 -Exactly
        Should -Invoke Get-GitHubFileContents -Times 0 -Exactly
        Should -Invoke Import-CommunityTemplate -Times 0 -Exactly
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $sev -eq 'Error' -and $message -match 'someone/their-templates' }
    }
}
