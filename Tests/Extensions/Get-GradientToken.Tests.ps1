BeforeAll {
    function Get-ExtensionAPIKey { param($Extension) $script:Secrets[$Extension] }
    . "$PSScriptRoot/../../Modules/CippExtensions/Public/Gradient/Get-GradientToken.ps1"
}

Describe 'Get-GradientToken' {
    It 'builds the token from the vendor key <Name>' -ForEach @(
        @{ Name = 'read from the key store when the settings hold the marker'; Saved = 'SentToKeyVault'; Expected = 'placeholder-vendor-1' }
        @{ Name = 'as saved when the settings still hold the value'; Saved = 'placeholder-vendor-2'; Expected = 'placeholder-vendor-2' }
    ) {
        $script:Secrets = @{ Gradient = 'placeholder-partner-key'; GradientVendorKey = 'placeholder-vendor-1' }

        $Token = (Get-GradientToken -Configuration ([pscustomobject]@{ VendorKey = $Saved })).'GRADIENT-TOKEN'

        [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Token)) | Should -Be "$($Expected):placeholder-partner-key"
    }
}
