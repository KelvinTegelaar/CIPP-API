# Office locales outside Intune's supported list snap to the closest supported locale of the same language.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $env:CIPPRootPath = $RepoRoot
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPOfficeAppBody.ps1')
    $script:Locales = { param($Languages) (Get-CIPPOfficeAppBody -Config @{ languages = $Languages } -WarningAction SilentlyContinue).localesToInstall }
}

Describe 'Get-CIPPOfficeAppBody locales' {
    It 'keeps the backend locale list identical to the frontend one' {
        $Read = { param($Path) [System.IO.File]::ReadAllText($Path).Replace("`r`n", "`n") }
        & $Read (Join-Path $RepoRoot 'Config/OfficeLanguageList.json') |
            Should -BeExactly (& $Read (Join-Path (Split-Path -Parent $RepoRoot) 'frontend/src/data/officeLanguageList.json'))
    }

    It 'keeps supported locales as they are' {
        & $script:Locales @('en-US', 'de-DE', 'pt-BR') | Should -Be @('en-US', 'de-DE', 'pt-BR')
    }

    It 'snaps regional variants to the supported locale of the same language' {
        & $script:Locales @('en-GB', 'de-CH', 'es-MX', 'ar-EG', 'fr-CA', 'nl-BE') |
            Should -Be @('en-US', 'de-DE', 'es-ES', 'ar-SA', 'fr-FR', 'nl-NL')
    }

    It 'prefers the candidate sharing the script or region' {
        & $script:Locales @('zh-HK', 'zh-SG', 'sr-Latn-ME', 'pt-AO') | Should -Be @('zh-TW', 'zh-CN', 'sr-latn-RS', 'pt-PT')
    }

    It 'accepts frontend {label, value} objects and removes duplicates after snapping' {
        & $script:Locales @(@{ label = 'English (UK)'; value = 'en-GB' }, 'en-US', 'en-AU') | Should -Be @('en-US')
    }

    It 'drops locales with no supported language and warns' {
        $Body = Get-CIPPOfficeAppBody -Config @{ languages = @('xx-YY', 'fr-FR') } -WarningVariable Warnings -WarningAction SilentlyContinue
        $Body.localesToInstall | Should -Be @('fr-FR')
        $Warnings | Should -HaveCount 1
    }
}
