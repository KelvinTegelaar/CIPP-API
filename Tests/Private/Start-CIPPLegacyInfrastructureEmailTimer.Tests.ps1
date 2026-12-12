# The daily email only goes out where the legacy infrastructure notice applies.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPLegacyInfrastructureNotice.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Entrypoints/Timer Functions/Start-CIPPLegacyInfrastructureEmailTimer.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Send-CIPPAlert.ps1')

    $script:EnvNames = @('CIPPNG', 'CIPP_HOSTED', 'AzureWebJobsStorage', 'NonLocalHostAzurite', 'CIPP_LEGACY_NOTICE_PREVIEW')
}

Describe 'Start-CIPPLegacyInfrastructureEmailTimer' {
    BeforeEach {
        $script:SavedEnv = @{}
        foreach ($Name in $script:EnvNames) {
            $script:SavedEnv[$Name] = [Environment]::GetEnvironmentVariable($Name)
            [Environment]::SetEnvironmentVariable($Name, $null)
        }
        Mock Send-CIPPAlert { 'sent' }
    }

    AfterEach {
        foreach ($Name in $script:EnvNames) {
            [Environment]::SetEnvironmentVariable($Name, $script:SavedEnv[$Name])
        }
    }

    It 'sends nothing on the new infrastructure' {
        $env:CIPPNG = 'true'
        Start-CIPPLegacyInfrastructureEmailTimer
        Should -Invoke Send-CIPPAlert -Times 0 -Exactly
    }

    It 'emails the notice and the migration guide on a Function App instance' {
        Start-CIPPLegacyInfrastructureEmailTimer
        Should -Invoke Send-CIPPAlert -Times 1 -Exactly -ParameterFilter {
            $Type -eq 'email' -and
            $Title -eq 'Your CIPP instance is no longer supported' -and
            $HTMLContent -like '*no longer supported*' -and
            $HTMLContent -like '*migrating-to-the-new-infrastructure*'
        }
    }
}
