BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($TableName) if ($TableName -eq 'Extensionsconfig') { $script:Extensions } else { $script:Stored } }
    function Add-CIPPAzDataTableEntity {
        param($Entity)
        if ($Entity.RowKey -eq 'CippNotifications') { $script:Saved = $Entity } else { $script:SecretWrites.Add($Entity.RowKey) }
    }
    function Assert-CIPPWebhookDestination { }
    function Get-CippKeyVaultName { 'vault' }
    function Set-CippKeyVaultSecret { param($Name) $script:SecretWrites.Add($Name) }
    function Remove-ExtensionAPIKey { param($Extension) $script:SecretRemovals.Add($Extension) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Set-CIPPNotificationConfig.ps1')
    $script:SecretFields = 'webhookAuthToken', 'webhookAuthPassword', 'webhookAuthHeaderValue', 'webhookAuthHeaders'
}

Describe 'Set-CIPPNotificationConfig stored webhook credentials' {
    BeforeEach {
        $script:Saved = $null
        $script:SecretWrites = [System.Collections.Generic.List[string]]::new()
        $script:SecretRemovals = [System.Collections.Generic.List[string]]::new()
        $script:Extensions = $null
        $script:Stored = [pscustomobject]@{
            webhook                = 'https://hooks.contoso.com/cipp'
            webhookAuthType        = 'bearer'
            webhookAuthToken       = 'SentToKeyVault'
            webhookAuthPassword    = 'SentToKeyVault'
            webhookAuthHeaderValue = 'SentToKeyVault'
            webhookAuthHeaders     = 'SentToKeyVault'
        }
    }

    It 'refuses a changed address while the stored <Label> would be reused, posted as <Posted>' -ForEach @(
        @{ Type = 'Bearer'; Label = 'bearer token'; Field = 'webhookAuthToken'; Posted = 'SentToKeyVault' }
        @{ Type = 'Bearer'; Label = 'bearer token'; Field = 'webhookAuthToken'; Posted = '' }
        @{ Type = 'Basic'; Label = 'basic password'; Field = 'webhookAuthPassword'; Posted = 'SentToKeyVault' }
        @{ Type = 'ApiKey'; Label = 'API key header value'; Field = 'webhookAuthHeaderValue'; Posted = 'SentToKeyVault' }
        @{ Type = 'CustomHeaders'; Label = 'custom headers'; Field = 'webhookAuthHeaders'; Posted = 'SentToKeyVault' }
    ) {
        $Credential = @{ $Field = $Posted }
        $Result = Set-CIPPNotificationConfig -webhook 'https://hooks2.contoso.com/cipp' -webhookAuthType $Type @Credential

        $Result | Should -BeLike "Failed to set configuration: The webhook address changed, so the stored $Label is not reused. Enter the $Label again*"
        $script:Saved | Should -BeNullOrEmpty
        $script:SecretWrites.Count | Should -Be 0
        $script:SecretRemovals.Count | Should -Be 0
    }

    It 'refuses a changed address when the saved marker is posted with nothing stored' {
        $script:Stored.webhookAuthToken = ''
        $Result = Set-CIPPNotificationConfig -webhook 'https://hooks2.contoso.com/cipp' -webhookAuthType 'Bearer' -webhookAuthToken 'SentToKeyVault'

        $Result | Should -BeLike 'Failed to set configuration: The webhook address changed*'
        $script:Saved | Should -BeNullOrEmpty
    }

    It 'saves a changed address with the token entered again and stops using the other stored credentials' {
        $Result = Set-CIPPNotificationConfig -webhook 'https://hooks2.contoso.com/cipp' -webhookAuthType 'Bearer' -webhookAuthToken 'placeholder-token' -webhookAuthPassword 'SentToKeyVault'

        $script:Saved.webhook | Should -Be 'https://hooks2.contoso.com/cipp'
        $script:Saved.webhookAuthToken | Should -Be 'SentToKeyVault'
        $script:SecretWrites | Should -Be @('CIPPNotificationsWebhookAuthToken')
        foreach ($Field in 'webhookAuthPassword', 'webhookAuthHeaderValue', 'webhookAuthHeaders') { $script:Saved[$Field] | Should -BeNullOrEmpty }
        $script:SecretRemovals | Should -Be @('CIPPNotificationsWebhookAuthPassword', 'CIPPNotificationsWebhookAuthHeaderValue', 'CIPPNotificationsWebhookAuthHeaders')
        $Result | Should -Be 'Successfully set the configuration. The webhook address changed, so these stored credentials are no longer used: basic password, API key header value, custom headers.'
    }

    It 'saves a changed address with authentication set to None and stops using every stored credential' {
        $Result = Set-CIPPNotificationConfig -webhook 'https://hooks2.contoso.com/cipp' -webhookAuthType 'None' -webhookAuthToken 'SentToKeyVault'

        $script:Saved.webhook | Should -Be 'https://hooks2.contoso.com/cipp'
        foreach ($Field in $script:SecretFields) { $script:Saved[$Field] | Should -BeNullOrEmpty }
        $script:SecretRemovals.Count | Should -Be 4
        $Result | Should -BeLike '*no longer used: bearer token, basic password, API key header value, custom headers.'
    }

    It 'refuses a changed address while the Cloudflare client secret is sent with webhooks' {
        $script:Extensions = [pscustomobject]@{ config = '{"CFZTNA":{"Enabled":true,"WebhookEnabled":true}}' }
        $Result = Set-CIPPNotificationConfig -webhook 'https://hooks2.contoso.com/cipp' -webhookAuthType 'Bearer' -webhookAuthToken 'placeholder-token'

        $Result | Should -BeLike 'Failed to set configuration: The webhook address changed, and the stored Cloudflare client secret is sent with webhooks*'
        $script:Saved | Should -BeNullOrEmpty
        $script:SecretWrites.Count | Should -Be 0
    }

    It 'saves <Name> without asking for the Cloudflare client secret' -ForEach @(
        @{ Name = 'a changed address while the webhook option is off'; Url = 'https://hooks2.contoso.com/cipp'; Cloudflare = '{"CFZTNA":{"Enabled":true,"WebhookEnabled":false}}' }
        @{ Name = 'a changed address while the Cloudflare integration is off'; Url = 'https://hooks2.contoso.com/cipp'; Cloudflare = '{"CFZTNA":{"Enabled":false,"WebhookEnabled":true}}' }
        @{ Name = 'an unchanged address while the webhook option is on'; Url = 'https://hooks.contoso.com/cipp'; Cloudflare = '{"CFZTNA":{"Enabled":true,"WebhookEnabled":true}}' }
    ) {
        $script:Extensions = [pscustomobject]@{ config = $Cloudflare }
        $Result = Set-CIPPNotificationConfig -webhook $Url -webhookAuthType 'Bearer' -webhookAuthToken 'placeholder-token'

        $Result | Should -BeLike 'Successfully set the configuration*'
        $script:Saved.webhook | Should -Be $Url
    }

    It 'keeps every stored credential when the address only differs by <Name>' -ForEach @(
        @{ Name = 'case'; Url = 'https://HOOKS.contoso.com/cipp' }
        @{ Name = 'a trailing slash'; Url = 'https://hooks.contoso.com/cipp/' }
    ) {
        $Result = Set-CIPPNotificationConfig -webhook $Url -webhookAuthType 'bearer' -webhookAuthToken 'SentToKeyVault'

        foreach ($Field in $script:SecretFields) { $script:Saved[$Field] | Should -Be 'SentToKeyVault' }
        $script:SecretRemovals.Count | Should -Be 0
        $Result | Should -Be 'Successfully set the configuration'
    }

    It 'stops using every stored credential when setup saves a different address without them' {
        $null = Set-CIPPNotificationConfig -webhook 'https://hooks2.contoso.com/cipp' -email 'alerts@contoso.com'

        foreach ($Field in $script:SecretFields) { $script:Saved[$Field] | Should -BeNullOrEmpty }
        $script:SecretWrites.Count | Should -Be 0
        $script:SecretRemovals.Count | Should -Be 4
    }
}
