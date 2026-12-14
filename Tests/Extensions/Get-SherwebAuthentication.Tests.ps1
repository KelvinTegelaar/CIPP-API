BeforeAll {
    function Get-CIPPTable { @{} }
    function Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = ($script:Config | ConvertTo-Json -Depth 5) } }
    function Get-ExtensionAPIKey { param($Extension) $script:Secrets[$Extension] }
    . "$PSScriptRoot/../../Modules/CippExtensions/Public/Sherweb/Get-SherwebAuthentication.ps1"
}

Describe 'Get-SherwebAuthentication' {
    It 'sends the subscription key <Name>' -ForEach @(
        @{ Name = 'read from the key store when the settings hold the marker'; Saved = 'SentToKeyVault'; Expected = 'placeholder-subscription-1' }
        @{ Name = 'as saved when the settings still hold the value'; Saved = 'placeholder-subscription-2'; Expected = 'placeholder-subscription-2' }
    ) {
        $script:Secrets = @{ Sherweb = 'placeholder-client-secret'; SherwebSubscriptionKey = 'placeholder-subscription-1' }
        $script:Config = @{ Sherweb = @{ clientId = 'placeholder-client-id'; SubscriptionKey = $Saved } }
        Mock Invoke-RestMethod { [pscustomobject]@{ access_token = 'placeholder-access-token' } }

        (Get-SherwebAuthentication).'Ocp-Apim-Subscription-Key' | Should -Be $Expected
    }
}
