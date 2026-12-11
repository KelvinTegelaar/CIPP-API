
function Send-CIPPAlert {
    <#
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        $Type,
        $Title,
        $HTMLContent,
        $JSONContent,
        $TenantFilter,
        $altEmail,
        $altWebhook,
        $APIName = 'Send Alert',
        $SchemaSource,
        $InvokingCommand,
        $Headers,
        $TableName,
        $RowKey = [string][guid]::NewGuid(),
        $Attachments,
        $AffectedUser,
        # Device the alert is about: IntuneId and/or EntraDeviceId and/or SerialNumber, DisplayName. PSA extensions that
        # can attach a device use it; the others ignore it.
        $AffectedDevice,
        $PsaTicketPriority,
        # The alert's severity, for PSA extensions that have a severity of their own.
        [string]$Severity,
        # PsaTicketPriority comes from an escalation step rather than the alert's own setting.
        [switch]$PsaPriorityEscalated,
        $PSAReference,
        $PSATicketId,
        $PSAConsolidationKey,
        [switch]$UseStandardizedSchema,
        # push only: the CIPP user (UPN) whose registered devices receive it
        $TargetUser,
        $PushMessage,
        $Url
    )
    Write-Information 'Shipping Alert'
    $Table = Get-CIPPTable -TableName SchedulerConfig
    $Filter = "RowKey eq 'CippNotifications' and PartitionKey eq 'CippNotifications'"
    $Config = [pscustomobject](Get-CIPPAzDataTableEntity @Table -Filter $Filter)

    if ($HTMLContent) {
        $HTMLContent = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $HTMLContent
    }

    if ($Type -eq 'push') {
        if ([string]::IsNullOrWhiteSpace($TargetUser)) { return 'No target user for push notification' }
        $SubTable = Get-CIPPTable -tablename 'PushSubscriptions'
        $Subscriptions = @(Get-CIPPAzDataTableEntity @SubTable -Filter "PartitionKey eq '$(ConvertTo-CIPPODataFilterValue -Value $TargetUser)'")
        if ($Subscriptions.Count -eq 0) { return "No push devices registered for $TargetUser" }

        $Keys = Get-CIPPVapidKeys
        $CippConfigTable = Get-CIPPTable -tablename 'Config'
        $CippUrl = (Get-CIPPAzDataTableEntity @CippConfigTable -Filter "PartitionKey eq 'InstanceProperties' and RowKey eq 'CIPPURL'").Value
        $Subject = if ($CippUrl) { "https://$CippUrl" } else { 'mailto:noreply@cipp.app' }
        $Payload = @{
            title = if ($Title) { "$Title" } else { 'CIPP' }
            body  = "$PushMessage"
            url   = if ($Url) { "$Url" } else { '/' }
        } | ConvertTo-Json -Compress

        $Sent = 0
        $Pruned = 0
        foreach ($Sub in $Subscriptions) {
            try {
                if ($PSCmdlet.ShouldProcess($Sub.DeviceName, 'Sending push notification')) {
                    $Result = [CIPP.WebPush]::Send($Sub.Endpoint, $Sub.P256dh, $Sub.Auth, $Payload, $Keys.PublicKey, $Keys.PrivateKey, $Subject, 86400)
                    if ($Result.IsSuccess) {
                        $Sent++
                    } elseif ($Result.IsGone) {
                        # The browser dropped the subscription; the row is dead weight.
                        Remove-AzDataTableEntity @SubTable -Entity $Sub -Force | Out-Null
                        $Pruned++
                        Write-LogMessage -API $APIName -message "Removed expired push subscription '$($Sub.DeviceName)' for $TargetUser (push service returned HTTP $($Result.StatusCode): $($Result.Content))" -Sev 'Info'
                    } else {
                        Write-LogMessage -API $APIName -message "Push to '$($Sub.DeviceName)' for $TargetUser failed with HTTP $($Result.StatusCode): $($Result.Content)" -Sev 'Warning'
                    }
                }
            } catch {
                Write-LogMessage -API $APIName -message "Push to '$($Sub.DeviceName)' for $TargetUser failed: $($_.Exception.Message)" -Sev 'Warning'
            }
        }
        $Summary = "Push sent to $Sent of $($Subscriptions.Count) device(s) for $TargetUser"
        if ($Pruned) { $Summary = "$Summary ($Pruned expired subscription(s) removed)" }
        return $Summary
    }

    if ($Type -eq 'email') {
        Write-Information 'Trying to send email'
        try {
            if ($Config.email -like '*@*' -or $altEmail -like '*@*') {
                $Recipients = if ($AltEmail) {
                    foreach ($Address in ($AltEmail -split '[,;]').Trim()) { if ($Address) { [pscustomobject]@{EmailAddress = @{Address = $Address } } } }
                } else {
                    $Config.email.split($(if ($Config.email -like '*,*') { ',' } else { ';' })).trim() | ForEach-Object {
                        if ($_ -like '*@*') {
                            ($Alias, $Domain) = $_ -split '@'
                            if ($Alias -match '%') {
                                # Allow for text replacement in alias portion of email address
                                $Alias = Get-CIPPTextReplacement -Text $Alias -Tenant $TenantFilter
                                $Recipient = "$Alias@$Domain"
                            } else {
                                $Recipient = $_
                            }
                            [pscustomobject]@{EmailAddress = @{Address = $Recipient } }
                        }
                    }
                }

                $PowerShellBody = [PSCustomObject]@{
                    message         = @{
                        subject      = $Title
                        body         = @{
                            contentType = 'HTML'
                            content     = $HTMLcontent
                        }
                        toRecipients = @($Recipients)
                    }
                    saveToSentItems = 'true'
                }

                # Add file attachments if provided. sendMail rejects a request body over 4MB, so attach in
                # order (the report PDF comes first); whatever no longer fits is uploaded to blob storage and
                # linked from the body instead, or omitted if the upload fails. The links fit in the 64KB slack.
                if ($Attachments -and $Attachments.Count -gt 0) {
                    $Budget = 4MB - 64KB - [System.Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -Compress -Depth 10 -InputObject $PowerShellBody))
                    $DownloadLinks = [System.Collections.Generic.List[string]]::new()
                    $FittingAttachments = @($Attachments | ForEach-Object {
                        $Size = ([string]$_.ContentBytes).Length + 512
                        if ($Size -le $Budget) {
                            $Budget = $Budget - $Size
                            @{
                                '@odata.type'  = '#microsoft.graph.fileAttachment'
                                name           = $_.Name
                                contentType    = $_.ContentType
                                contentBytes   = $_.ContentBytes
                            }
                        } else {
                            $Attachment = $_
                            try {
                                $Url = New-CIPPReportAttachmentLink -Name $Attachment.Name -ContentBytes $Attachment.ContentBytes -ContentType $Attachment.ContentType
                                $DownloadLinks.Add("<li><a href=`"$([System.Net.WebUtility]::HtmlEncode($Url))`">$([System.Net.WebUtility]::HtmlEncode($Attachment.Name))</a></li>")
                            } catch {
                                Write-LogMessage -API 'Webhook Alerts' -tenant $TenantFilter -message "Omitting attachment $($Attachment.Name) from '$Title': too large for email and the blob upload failed: $($_.Exception.Message)" -sev Warning
                            }
                        }
                    })
                    if ($FittingAttachments.Count -gt 0) {
                        $PowerShellBody.message.attachments = $FittingAttachments
                    }
                    if ($DownloadLinks.Count -gt 0) {
                        $PowerShellBody.message.body.content = "$HTMLContent<p>The following attachment(s) were too large to attach to this email. Download them directly here:</p><ul>$($DownloadLinks -join '')</ul>"
                    }
                }

                $JSONBody = ConvertTo-Json -Compress -Depth 10 -InputObject $PowerShellBody

                if ($PSCmdlet.ShouldProcess($($Recipients.EmailAddress.Address -join ', '), 'Sending email')) {
                    $null = New-GraphPostRequest -uri 'https://graph.microsoft.com/v1.0/me/sendMail' -tenantid $env:TenantID -NoAuthCheck $true -type POST -body ($JSONBody)
                }

                $LogData = @{
                    Recipients = $Recipients
                }
                Write-LogMessage -API 'Webhook Alerts' -message "Sent an email alert: $Title" -tenant $TenantFilter -sev Info -LogData $LogData
                return "Sent an email alert: $Title"
            }

        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            Write-Information "Could not send webhook alert to email: $($ErrorMessage.NormalizedError)"
            Write-LogMessage -API 'Webhook Alerts' -message "Could not send webhook alerts to email. $($_.Exception.Message)" -tenant $TenantFilter -sev Error -LogData $ErrorMessage
            return "Could not send webhook alert to email: $($ErrorMessage.NormalizedError)"
        }
    }

    if ($Type -eq 'table' -and $TableName) {
        Write-Information 'Trying to send to Table'
        try {
            $Table = Get-CIPPTable -TableName $TableName
            $Alert = @{
                PartitionKey = $TenantFilter ?? 'Alert'
                RowKey       = $RowKey
                Title        = $Title
                Data         = [string]$JSONContent
                Tenant       = $TenantFilter
            }
            Add-CIPPAzDataTableEntity @Table -Entity $Alert
            return $Alert.RowKey
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            Write-Information "Could not send alerts to table: $($ErrorMessage.NormalizedError)"
            Write-LogMessage -API 'Webhook Alerts' -message "Could not send alerts to table: $($ErrorMessage.NormalizedError)" -tenant $TenantFilter -sev Error -LogData $ErrorMessage
        }
    }

    if ($Type -eq 'webhook') {
        Write-Information 'Trying to send webhook'

        $GetWebhookSecret = {
            param(
                [string]$SecretName
            )

            if ($env:AzureWebJobsStorage -eq 'UseDevelopmentStorage=true' -or $env:NonLocalHostAzurite -eq 'true') {
                $DevSecretsTable = Get-CIPPTable -tablename 'DevSecrets'
                return (Get-CIPPAzDataTableEntity @DevSecretsTable -Filter "PartitionKey eq '$SecretName' and RowKey eq '$SecretName'").APIKey
            }

            $KeyVaultName = Get-CippKeyVaultName
            return (Get-CippKeyVaultSecret -VaultName $KeyVaultName -Name $SecretName -AsPlainText)
        }

        $RequestHeaders = @{}
        if ($Headers -is [hashtable]) {
            foreach ($HeaderName in $Headers.Keys) {
                $RequestHeaders[$HeaderName] = $Headers[$HeaderName]
            }
        }

        # Stored webhook and Cloudflare credentials only go to the URL saved in notification settings.
        $SendStoredCredentials = [string]::IsNullOrWhiteSpace($AltWebhook) -or $AltWebhook -eq $Config.webhook
        $WebhookAuthType = if ($SendStoredCredentials) { [string]$Config.webhookAuthType } else { '' }
        switch ($WebhookAuthType.ToLowerInvariant()) {
            'bearer' {
                $WebhookAuthToken = [string]$Config.webhookAuthToken
                if ($WebhookAuthToken -eq 'SentToKeyVault') {
                    $WebhookAuthToken = & $GetWebhookSecret -SecretName 'CIPPNotificationsWebhookAuthToken'
                }
                if (![string]::IsNullOrWhiteSpace($WebhookAuthToken)) {
                    $RequestHeaders['Authorization'] = "Bearer $WebhookAuthToken"
                }
            }
            'basic' {
                $WebhookAuthPassword = [string]$Config.webhookAuthPassword
                if ($WebhookAuthPassword -eq 'SentToKeyVault') {
                    $WebhookAuthPassword = & $GetWebhookSecret -SecretName 'CIPPNotificationsWebhookAuthPassword'
                }
                if (![string]::IsNullOrWhiteSpace($Config.webhookAuthUsername) -and ![string]::IsNullOrWhiteSpace($WebhookAuthPassword)) {
                    $BasicAuthBytes = [System.Text.Encoding]::UTF8.GetBytes("$($Config.webhookAuthUsername):$WebhookAuthPassword")
                    $RequestHeaders['Authorization'] = 'Basic {0}' -f [System.Convert]::ToBase64String($BasicAuthBytes)
                }
            }
            'apikey' {
                $WebhookAuthHeaderValue = [string]$Config.webhookAuthHeaderValue
                if ($WebhookAuthHeaderValue -eq 'SentToKeyVault') {
                    $WebhookAuthHeaderValue = & $GetWebhookSecret -SecretName 'CIPPNotificationsWebhookAuthHeaderValue'
                }
                if (![string]::IsNullOrWhiteSpace($Config.webhookAuthHeaderName) -and ![string]::IsNullOrWhiteSpace($WebhookAuthHeaderValue)) {
                    $RequestHeaders[$Config.webhookAuthHeaderName] = $WebhookAuthHeaderValue
                }
            }
            'customheaders' {
                $WebhookAuthHeaders = [string]$Config.webhookAuthHeaders
                if ($WebhookAuthHeaders -eq 'SentToKeyVault') {
                    $WebhookAuthHeaders = & $GetWebhookSecret -SecretName 'CIPPNotificationsWebhookAuthHeaders'
                }
                if (![string]::IsNullOrWhiteSpace($WebhookAuthHeaders)) {
                    try {
                        $CustomHeaders = $WebhookAuthHeaders | ConvertFrom-Json -AsHashtable
                        if ($CustomHeaders -is [hashtable]) {
                            foreach ($HeaderName in $CustomHeaders.Keys) {
                                if (![string]::IsNullOrWhiteSpace([string]$HeaderName)) {
                                    $RequestHeaders[[string]$HeaderName] = [string]$CustomHeaders[$HeaderName]
                                }
                            }
                        }
                    } catch {
                        Write-LogMessage -API 'Webhook Alerts' -message 'Webhook custom headers JSON is invalid. Continuing without custom auth headers.' -tenant $TenantFilter -sev Warning
                    }
                }
            }
        }

        $ExtensionTable = Get-CIPPTable -TableName Extensionsconfig
        $ExtensionConfig = Get-CIPPAzDataTableEntity @ExtensionTable

        # Check if config exists and is not null before parsing
        if ($ExtensionConfig.config -and -not [string]::IsNullOrWhiteSpace($ExtensionConfig.config)) {
            $Configuration = $ExtensionConfig.config | ConvertFrom-Json
        } else {
            $Configuration = $null
        }

        if ($SendStoredCredentials -and $Configuration.CFZTNA.WebhookEnabled -eq $true -and $Configuration.CFZTNA.Enabled -eq $true) {
            $CFAPIKey = Get-ExtensionAPIKey -Extension 'CFZTNA' -Address $Config.webhook
            $RequestHeaders['CF-Access-Client-Id'] = $Configuration.CFZTNA.ClientId
            $RequestHeaders['CF-Access-Client-Secret'] = "$CFAPIKey"
            Write-Information 'CF-Access-Client-Id and CF-Access-Client-Secret headers added to webhook API request'
        }

        $UseStandardizedWebhookSchema = [boolean]$Config.UseStandardizedSchema
        if ($PSBoundParameters.ContainsKey('UseStandardizedSchema')) {
            $UseStandardizedWebhookSchema = [boolean]$UseStandardizedSchema
        }

        $EffectiveTitle = if ([string]::IsNullOrWhiteSpace($Title)) {
            '{0} - {1} - Webhook Alert' -f $APIName, $TenantFilter
        } else {
            $Title
        }

        $EffectiveSchemaSource = if (![string]::IsNullOrWhiteSpace($SchemaSource)) {
            $SchemaSource
        } elseif (![string]::IsNullOrWhiteSpace($APIName)) {
            $APIName
        } else {
            'CIPP'
        }

        $WebhookContent = if ($UseStandardizedWebhookSchema) {
            New-CIPPStandardizedWebhookSchema -Title $EffectiveTitle -TenantFilter $TenantFilter -Payload $JSONContent -Source $EffectiveSchemaSource -InvokingCommand $InvokingCommand
        } else {
            $JSONContent
        }

        if ($WebhookContent -isnot [string]) {
            $WebhookContent = $WebhookContent | ConvertTo-Json -Compress -Depth 50
        }

        $ReplacedContent = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $WebhookContent -EscapeForJson
        try {
            if (![string]::IsNullOrWhiteSpace($Config.webhook) -or ![string]::IsNullOrWhiteSpace($AltWebhook)) {
                $webhook = if ($AltWebhook) { $AltWebhook } else { $Config.webhook }
                Assert-CIPPWebhookDestination -Uri $webhook
                # Configured headers must not be able to pose as a signed-in user or a proxy to the receiver.
                foreach ($HeaderName in @($RequestHeaders.Keys)) {
                    if ($HeaderName -match '^(x-ms-client-principal|x-forwarded-|host$)') {
                        $RequestHeaders.Remove($HeaderName)
                        Write-LogMessage -API 'Webhook Alerts' -message "Webhook header '$HeaderName' is not allowed and was not sent." -tenant $TenantFilter -sev Warning
                    }
                }
                if ($PSCmdlet.ShouldProcess($webhook, 'Sending webhook')) {
                    $RestMethod = @{
                        Uri                = $webhook
                        Method             = 'POST'
                        ContentType        = 'application/json'
                        StatusCodeVariable = 'WebhookStatusCode'
                        SkipHttpErrorCheck = $true
                        # Redirects are followed by hand below so every hop gets the destination check.
                        MaximumRedirection      = 0
                        ResponseHeadersVariable = 'WebhookResponseHeaders'
                    }
                    $RedirectCount = 0
                    if ($RequestHeaders.Count -gt 0) {
                        $RestMethod['Headers'] = $RequestHeaders
                    }
                    $MaxRetries = 3
                    $RetryCount = 0
                    $RequestSuccessful = $false
                    do {
                        $ConnectionFailed = $false
                        try {
                            switch -wildcard ($webhook) {
                                '*webhook.office.com*' {
                                    if ($UseStandardizedWebhookSchema) {
                                        $RestMethod['Body'] = $ReplacedContent
                                        $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                    } else {
                                        $TeamsBody = [PSCustomObject]@{
                                            text = "You've setup your alert policies to be alerted whenever specific events happen. We've found some of these events in the log. <br><br>$ReplacedContent"
                                        } | ConvertTo-Json -Compress
                                        $RestMethod['Body'] = $TeamsBody
                                        $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                    }
                                }
                                '*discord.com*' {
                                    if ($UseStandardizedWebhookSchema) {
                                        $RestMethod['Body'] = $ReplacedContent
                                        $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                    } else {
                                        $DiscordBody = [PSCustomObject]@{
                                            content = "You've setup your alert policies to be alerted whenever specific events happen. We've found some of these events in the log. ``````$ReplacedContent``````"
                                        } | ConvertTo-Json -Compress
                                        $RestMethod['Body'] = $DiscordBody
                                        $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                    }
                                }
                                '*slack.com*' {
                                    if ($UseStandardizedWebhookSchema) {
                                        $RestMethod['Body'] = $ReplacedContent
                                        $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                    } else {
                                        $SlackBlocks = Get-SlackAlertBlocks -JSONBody $JSONContent
                                        if ($SlackBlocks.blocks) {
                                            $SlackBody = $SlackBlocks | ConvertTo-Json -Depth 10 -Compress
                                        } else {
                                            $SlackBody = [PSCustomObject]@{
                                                text = "You've setup your alert policies to be alerted whenever specific events happen. We've found some of these events in the log. ``````$ReplacedContent``````"
                                            } | ConvertTo-Json -Compress
                                        }
                                        $RestMethod['Body'] = $SlackBody
                                        $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                    }
                                }
                                default {
                                    $RestMethod['Body'] = $ReplacedContent
                                    $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                }
                            }
                            # Like the HTTP client would, 301-303 continue as a GET and 307/308 repeat the POST.
                            while ($WebhookStatusCode -in 301, 302, 303, 307, 308 -and $RedirectCount -lt 3 -and ($RedirectTo = [string]($WebhookResponseHeaders.Location | Select-Object -First 1))) {
                                $RedirectCount++
                                $RestMethod.Uri = [uri]::new([uri]$RestMethod.Uri, $RedirectTo).AbsoluteUri
                                Assert-CIPPWebhookDestination -Uri $RestMethod.Uri
                                if ($WebhookStatusCode -in 307, 308) {
                                    $WebhookResponse = Invoke-CIPPRestMethod @RestMethod
                                } else {
                                    $FollowUp = @{} + $RestMethod
                                    $FollowUp.Method = 'GET'
                                    $FollowUp.Remove('Body')
                                    $FollowUp.Remove('ContentType')
                                    $WebhookResponse = Invoke-CIPPRestMethod @FollowUp
                                }
                            }
                        } catch [System.Net.Http.HttpRequestException] {
                            if ($RetryCount -ge $MaxRetries) { throw }
                            $ConnectionFailed = $true
                            $WebhookStatusCode = $null
                        }
                        if ($ConnectionFailed -or $WebhookStatusCode -eq 429 -or $WebhookStatusCode -ge 500) {
                            $RetryCount++
                            if ($RetryCount -le $MaxRetries) {
                                $WaitSeconds = Get-Random -Minimum 2 -Maximum 5
                                Write-LogMessage -API 'Webhook Alerts' -message "Webhook to $webhook failed with $($WebhookStatusCode ?? 'no response'), retrying in $WaitSeconds seconds (attempt $RetryCount/$MaxRetries)" -tenant $TenantFilter -sev Warning
                                Start-Sleep -Seconds $WaitSeconds
                            }
                        } else {
                            $RequestSuccessful = $true
                        }
                    } while (-not $RequestSuccessful -and $RetryCount -le $MaxRetries)
                }
                $LogData = @{
                    WebhookUrl = $webhook
                    StatusCode = $WebhookStatusCode
                    Response   = $WebhookResponse
                }
                if ($WebhookStatusCode -ge 200 -and $WebhookStatusCode -lt 300) {
                    Write-LogMessage -API 'Webhook Alerts' -message "Sent Webhook alert $title to External webhook. Status code: $WebhookStatusCode" -tenant $TenantFilter -sev Info -LogData $LogData
                    return "Sent webhook to $webhook with status code: $WebhookStatusCode"
                } else {
                    Write-LogMessage -API 'Webhook Alerts' -message "Webhook alert $title failed. $WebhookResponse" -tenant $TenantFilter -sev Error -LogData $LogData
                    return "Error: Webhook returned status code $WebhookStatusCode for $webhook - Response: $WebhookResponse"
                }
            } else {
                Write-LogMessage -API 'Webhook Alerts' -message 'No webhook URL configured' -sev Warning
            }

        } catch {
            $ErrorObject = Get-CippException -Exception $_
            $ErrorObject | Add-Member -NotePropertyName WebhookUrl -NotePropertyValue ($Config.webhook ?? $AltWebhook) -Force
            Write-Information "Could not send alerts to webhook: $($_.Exception.Message)"
            Write-LogMessage -API 'Webhook Alerts' -message "Could not send alerts to webhook: $($_.Exception.Message)" -tenant $TenantFilter -sev Error -LogData $ErrorObject
            return "Error: Could not send alerts to webhook $($_.Exception.Message)"
        }
    }

    if ($Type -eq 'psa') {
        Write-Information 'Trying to send to PSA'
        if (-not $config.sendtoIntegration) {
            # The extension test button bypasses this gate, so log the skip where the operator looks.
            Write-Information 'PSA delivery skipped: sendtoIntegration is disabled in CippNotifications config. Enable it under Settings -> Notifications to route alerts to your PSA.'
            Write-LogMessage -API 'Webhook Alerts' -tenant $TenantFilter -message "PSA delivery skipped for '$Title': 'Send to integration' is off under Settings > Notifications, so no PSA ticket was raised." -sev Warning
            return 'Skipped: PSA delivery is disabled in the notification settings'
        }
        if ($PSCmdlet.ShouldProcess('PSA', 'Sending alert')) {
            try {
                # Tag every CIPP-generated PSA ticket title with a "[CIPP]" prefix so technicians
                # can filter, group and search for them in HaloPSA's ticket views with one query.
                # The prefix is only added on the PSA path - email and webhook subjects keep the
                # untouched title to preserve existing recipient inbox rules.
                $PsaTitle = if ($Title -match '^\[CIPP\]\s') { "$Title" } else { "[CIPP] $Title" }
                $Alert = @{
                    TenantId   = $TenantFilter
                    AlertText  = "$HTMLContent"
                    AlertTitle = "$PsaTitle"
                }
                if ($PSAReference) {
                    # Passed through verbatim - what a reference means is the PSA extension's call.
                    $Alert.Reference = $PSAReference
                    Write-Information "PSA alert reference: $PSAReference"
                }
                if ($PSATicketId) {
                    $Alert.PsaTicketId = $PSATicketId
                    Write-Information "PSA alert target ticket: $PSATicketId"
                }
                if ($PSAConsolidationKey) {
                    # Optional stable key for PSA extensions that support consolidation.
                    # Extensions that do not consume this property remain unaffected.
                    $Alert.PSAConsolidationKey = $PSAConsolidationKey
                    Write-Information 'PSA alert consolidation key supplied'
                }
                if ($AffectedUser) {
                    $Alert.AffectedUser = $AffectedUser
                    $UserLabel = if ($AffectedUser.UPN) { $AffectedUser.UPN } elseif ($AffectedUser.AzureOID) { "OID:$($AffectedUser.AzureOID)" } else { 'unknown' }
                    Write-Information "PSA alert AffectedUser: $UserLabel"
                }
                if ($AffectedDevice) {
                    $Alert.AffectedDevice = $AffectedDevice
                    Write-Information "PSA alert AffectedDevice: $($AffectedDevice.DisplayName ?? $AffectedDevice.SerialNumber ?? $AffectedDevice.IntuneId)"
                }
                if ($Severity) { $Alert.Severity = $Severity }
                if ($PsaPriorityEscalated) { $Alert.PsaPriorityEscalated = $true }
                if ($PsaTicketPriority) {
                    $Alert.PsaTicketPriority = $PsaTicketPriority
                    Write-Information "PSA alert priority override: $PsaTicketPriority"
                }
                # Extensions report failure in their return value, one line per extension.
                $PsaOutput = @(New-CippExtAlert -Alert $Alert)
                $PsaResult = ($PsaOutput -join ' ').Trim()
                $Failure = (@($PsaOutput | Where-Object { "$_" -match '^(Failed|Error)' }) -join ' ').Trim()
                if ($Failure) {
                    Write-LogMessage -API 'Webhook Alerts' -tenant $TenantFilter -message "PSA delivery failed for '$Title': $Failure" -sev Error
                    return "Error: $Failure"
                }
                Write-LogMessage -API 'Webhook Alerts' -tenant $TenantFilter -message "Sent PSA alert $title" -sev Info
                # Same shape as the email and webhook branches; the text carries the ticket id.
                return "Sent PSA alert: $title$(if ($PsaResult) { " - $PsaResult" })"
            } catch {
                $ErrorMessage = Get-CippException -Exception $_
                Write-Information "Could not send alerts to ticketing system: $($ErrorMessage.NormalizedError)"
                Write-LogMessage -API 'Webhook Alerts' -tenant $TenantFilter -message "Could not send alerts to ticketing system: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
                return "Error: Could not send alerts to ticketing system: $($ErrorMessage.NormalizedError)"
            }
        }
    }
}
