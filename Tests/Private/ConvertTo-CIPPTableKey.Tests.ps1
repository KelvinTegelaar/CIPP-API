BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPTableKey.ps1')
}

Describe 'ConvertTo-CIPPTableKey' {
    It 'replaces forbidden path and wildcard characters with underscore by default' {
        ConvertTo-CIPPTableKey -Value 'a/b\c#d?e' | Should -Be 'a_b_c_d_e'
    }

    It 'strips ASCII and C1 control characters' {
        $InputValue = "ok$([char]0x00)$([char]0x1F)mid$([char]0x7F)$([char]0x9F)end"
        ConvertTo-CIPPTableKey -Value $InputValue | Should -Be 'okmidend'
    }

    It 'supports a custom replacement character' {
        ConvertTo-CIPPTableKey -Value '1.0/2.0?beta' -Replacement '-' | Should -Be '1.0-2.0-beta'
    }

    It 'accepts an empty string' {
        ConvertTo-CIPPTableKey -Value '' | Should -Be ''
    }
}
