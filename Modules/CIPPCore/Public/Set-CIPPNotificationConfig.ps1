function Set-CIPPNotificationConfig {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Wraps a webhook auth config value in a SecureString only to satisfy Set-CippKeyVaultSecret; the value is written to Azure Key Vault (encrypted at rest)')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingUsernameAndPasswordParams', '', Justification = 'webhookAuthUsername/webhookAuthPassword are stored config values for an outbound webhook integration, not interactive credentials')]
    param (
        $email,
        $webhook,
        $webhookAuthType,
        $webhookAuthToken,
        $webhookAuthUsername,
        $webhookAuthPassword,
        $webhookAuthHeaderName,
        $webhookAuthHeaderValue,
        $webhookAuthHeaders,
        $onepertenant,
        $logsToInclude,
        $sendtoIntegration,
        $sev,
        [boolean]$UseStandardizedSchema
    )

    try {
        if (-not [string]::IsNullOrWhiteSpace($webhook)) { Assert-CIPPWebhookDestination -Uri $webhook }
        $Table = Get-CIPPTable -TableName SchedulerConfig
        $ExistingConfig = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippNotifications' and RowKey eq 'CippNotifications'"
        $WebhookMoved = "$webhook".Trim().TrimEnd('/') -ne "$($ExistingConfig.webhook)".Trim().TrimEnd('/')

        $StoreWebhookSecret = {
            param(
                [string]$SecretName,
                [string]$SecretValue
            )

            if ($env:AzureWebJobsStorage -eq 'UseDevelopmentStorage=true' -or $env:NonLocalHostAzurite -eq 'true') {
                $DevSecretsTable = Get-CIPPTable -tablename 'DevSecrets'
                $Secret = [PSCustomObject]@{
                    'PartitionKey' = $SecretName
                    'RowKey'       = $SecretName
                    'APIKey'       = $SecretValue
                }
                Add-CIPPAzDataTableEntity @DevSecretsTable -Entity $Secret -Force | Out-Null
            } else {
                $KeyVaultName = Get-CippKeyVaultName
                Set-CippKeyVaultSecret -VaultName $KeyVaultName -Name $SecretName -SecretValue (ConvertTo-SecureString -AsPlainText -Force -String $SecretValue) | Out-Null
            }
        }

        $WebhookSecretMap = @(
            @{ Field = 'webhookAuthToken'; Type = 'bearer'; Label = 'bearer token'; SecretName = 'CIPPNotificationsWebhookAuthToken'; Value = [string]$webhookAuthToken }
            @{ Field = 'webhookAuthPassword'; Type = 'basic'; Label = 'basic password'; SecretName = 'CIPPNotificationsWebhookAuthPassword'; Value = [string]$webhookAuthPassword }
            @{ Field = 'webhookAuthHeaderValue'; Type = 'apikey'; Label = 'API key header value'; SecretName = 'CIPPNotificationsWebhookAuthHeaderValue'; Value = [string]$webhookAuthHeaderValue }
            @{ Field = 'webhookAuthHeaders'; Type = 'customheaders'; Label = 'custom headers'; SecretName = 'CIPPNotificationsWebhookAuthHeaders'; Value = [string]$webhookAuthHeaders }
        )

        if ($WebhookMoved -and "$webhook".Trim()) {
            $ExtensionTable = Get-CIPPTable -TableName Extensionsconfig
            $ExtensionConfig = (Get-CIPPAzDataTableEntity @ExtensionTable).config
            $Cloudflare = if ($ExtensionConfig) { ($ExtensionConfig | ConvertFrom-Json).CFZTNA }
            if ($Cloudflare.WebhookEnabled -eq $true -and $Cloudflare.Enabled -eq $true) {
                throw "The webhook address changed, and the stored Cloudflare client secret is sent with webhooks, so it is not reused. On the Cloudflare integration, turn off 'Use CloudFlare Service Account credentials with webhooks' and save, save the new webhook address, then turn the option on again and enter the Cloudflare client secret."
            }
            foreach ($SecretInfo in $WebhookSecretMap) {
                $Reused = [string]::IsNullOrWhiteSpace($SecretInfo.Value) -or $SecretInfo.Value -eq 'SentToKeyVault'
                if ($SecretInfo.Type -eq $webhookAuthType -and $Reused -and ($SecretInfo.Value -or $ExistingConfig.($SecretInfo.Field))) {
                    throw "The webhook address changed, so the stored $($SecretInfo.Label) is not reused. Enter the $($SecretInfo.Label) again, or set Webhook Endpoint Authentication to None, and save."
                }
            }
        }

        $WebhookSecretMarkers = @{}
        $RemovedSecrets = [System.Collections.Generic.List[string]]::new()
        foreach ($SecretInfo in $WebhookSecretMap) {
            $IncomingValue = [string]$SecretInfo.Value
            $ExistingValue = [string]$ExistingConfig.($SecretInfo.Field)

            if (![string]::IsNullOrWhiteSpace($IncomingValue) -and $IncomingValue -ne 'SentToKeyVault') {
                & $StoreWebhookSecret -SecretName $SecretInfo.SecretName -SecretValue $IncomingValue
                $WebhookSecretMarkers[$SecretInfo.Field] = 'SentToKeyVault'
            } elseif (-not $WebhookMoved -and ($IncomingValue -eq 'SentToKeyVault' -or $ExistingValue -eq 'SentToKeyVault')) {
                $WebhookSecretMarkers[$SecretInfo.Field] = 'SentToKeyVault'
            } else {
                $WebhookSecretMarkers[$SecretInfo.Field] = ''
                if ($ExistingValue -eq 'SentToKeyVault') {
                    $null = Remove-ExtensionAPIKey -Extension $SecretInfo.SecretName
                    $RemovedSecrets.Add($SecretInfo.Label)
                }
            }
        }

        $SchedulerConfig = @{
            'tenant'                 = 'Any'
            'tenantid'               = 'TenantId'
            'type'                   = 'CIPPNotifications'
            'schedule'               = 'Every 15 minutes'
            'Severity'               = [string]$sev
            'email'                  = "$($email)"
            'webhook'                = "$($webhook)"
            'webhookAuthType'        = "$($webhookAuthType)"
            'webhookAuthToken'       = "$($WebhookSecretMarkers.webhookAuthToken)"
            'webhookAuthUsername'    = "$($webhookAuthUsername)"
            'webhookAuthPassword'    = "$($WebhookSecretMarkers.webhookAuthPassword)"
            'webhookAuthHeaderName'  = "$($webhookAuthHeaderName)"
            'webhookAuthHeaderValue' = "$($WebhookSecretMarkers.webhookAuthHeaderValue)"
            'webhookAuthHeaders'     = "$($WebhookSecretMarkers.webhookAuthHeaders)"
            'onePerTenant'           = [boolean]$onePerTenant
            'sendtoIntegration'      = [boolean]$sendtoIntegration
            'UseStandardizedSchema'  = [boolean]$UseStandardizedSchema
            'includeTenantId'        = $true
            'PartitionKey'           = 'CippNotifications'
            'RowKey'                 = 'CippNotifications'
        }
        foreach ($logvalue in [pscustomobject]$logsToInclude) {
            $SchedulerConfig[([pscustomobject]$logvalue.value)] = $true
        }

        Add-CIPPAzDataTableEntity @Table -Entity $SchedulerConfig -Force | Out-Null
        if ($RemovedSecrets.Count -gt 0) {
            return "Successfully set the configuration. The webhook address changed, so these stored credentials are no longer used: $($RemovedSecrets -join ', ')."
        }
        return 'Successfully set the configuration'
    } catch {
        return "Failed to set configuration: $($_.Exception.message)"
    }
}
