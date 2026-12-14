BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $env:CIPPRootPath = $RepoRoot
    function Invoke-RestMethod { param($Uri) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Get-CIPPBecRogueAppFeed.ps1')
    $script:CippApps = @((Get-Content -Raw (Join-Path $RepoRoot 'Config/MaliciousApps.json') | ConvertFrom-Json).applications)
}

Describe 'Get-CIPPBecRogueAppFeed' {
    BeforeEach {
        $script:CippBecRogueAppMemo = $null
        Mock Invoke-RestMethod { }
    }

    It 'returns every app on the CIPP list keyed by lowercase appId, without calling an external feed' {
        $Result = Get-CIPPBecRogueAppFeed

        Should -Invoke Invoke-RestMethod -Times 0
        $Expected = @($script:CippApps.appId | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object -Unique)
        @($Result.Apps.Keys | Sort-Object) | Should -Be $Expected
        $Result.Count | Should -Be $Expected.Count

        $App = $script:CippApps | Where-Object { $_.appId } | Select-Object -First 1
        $Entry = $Result.Apps[$App.appId.ToLowerInvariant()]
        $Entry.Name | Should -BeExactly $App.name
        $Entry.Description | Should -BeExactly $App.description
        @($Entry.Categories) | Should -Be @($App.categories)
    }

    It 'returns an empty catalog without throwing, and does not keep it, when the list cannot be read' {
        $Saved = $env:CIPPRootPath
        try {
            $env:CIPPRootPath = Join-Path $TestDrive 'missing'
            $Result = Get-CIPPBecRogueAppFeed
            $Result.Count | Should -Be 0
            $script:CippBecRogueAppMemo | Should -BeNullOrEmpty
        } finally {
            $env:CIPPRootPath = $Saved
        }
        (Get-CIPPBecRogueAppFeed).Count | Should -BeGreaterThan 0
    }
}
