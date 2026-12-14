BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Test-CIPPSharePointGuestUser.ps1')
}

Describe 'Test-CIPPSharePointGuestUser' {
    It 'returns true when SharePoint guest flags are set' {
        Test-CIPPSharePointGuestUser -User ([pscustomobject]@{ IsShareByEmailGuestUser = $true; LoginName = 'i:0#.f|membership|user@contoso.com' }) | Should -BeTrue
        Test-CIPPSharePointGuestUser -User ([pscustomobject]@{ IsEmailAuthenticationGuestUser = $true; LoginName = 'i:0#.f|membership|user@contoso.com' }) | Should -BeTrue
    }

    It 'returns true for external and SPO guest login markers (<LoginName>)' -ForEach @(
        @{ LoginName = 'i:0#.f|membership|guest_example.com#EXT#@contoso.onmicrosoft.com' }
        @{ LoginName = 'i:0#.f|membership|urn%3aspo%3aguest#guest@example.com' }
        @{ LoginName = 'i:0#.f|membership|urn:spo:guest#guest@example.com' }
    ) {
        Test-CIPPSharePointGuestUser -User ([pscustomobject]@{ LoginName = $LoginName }) | Should -BeTrue
        Test-CIPPSharePointGuestUser -LoginName $LoginName | Should -BeTrue
    }

    It 'returns false for regular tenant users and null inputs' {
        Test-CIPPSharePointGuestUser -User ([pscustomobject]@{ IsShareByEmailGuestUser = $false; IsEmailAuthenticationGuestUser = $false; LoginName = 'i:0#.f|membership|alice@contoso.com' }) | Should -BeFalse
        Test-CIPPSharePointGuestUser -User $null | Should -BeFalse
        Test-CIPPSharePointGuestUser -LoginName 'i:0#.f|membership|alice@contoso.com' | Should -BeFalse
        Test-CIPPSharePointGuestUser -LoginName '' | Should -BeFalse
    }
}
