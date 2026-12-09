function Test-CIPPAccessPermissions {
    <#
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        $TenantFilter,
        $APIName = 'Access Check',
        $Headers,
        [string]$PartnerTenantId
    )

    $User = $Headers
    Write-LogMessage -Headers $User -API $APINAME -message 'Started permissions check' -Sev 'Debug'
    $Messages = [System.Collections.Generic.List[string]]::new()
    $ErrorMessages = [System.Collections.Generic.List[string]]::new()
    $WarningMessages = [System.Collections.Generic.List[string]]::new()
    $UngrantedPermissions = [System.Collections.Generic.List[object]]::new()
    $MissingPermissions = [System.Collections.Generic.List[string]]::new()
    $Links = [System.Collections.Generic.List[object]]::new()
    $AccessTokenDetails = [PSCustomObject]@{
        AppId             = ''
        AppName           = ''
        Audience          = ''
        AuthMethods       = ''
        IPAddress         = ''
        Name              = ''
        Scope             = ''
        TenantId          = ''
        UserPrincipalName = ''
    }
    $Success = $true
    try {
        $null = Get-CIPPAuthentication
        if (!$PartnerTenantId) { $PartnerTenantId = $env:TenantID }
        $IsPrimaryPartner = $PartnerTenantId -eq $env:TenantID
        $GraphToken = Get-GraphToken -returnRefresh $true -SkipCache $true -tenantid $PartnerTenantId

        # Read the token before any Graph call: when CIPP-SAM holds no grants those calls throw, and
        # these two checks are what tell the user how to recover.
        try {
            $AccessTokenDetails = Read-JwtAccessDetails -Token $GraphToken.access_token -erroraction SilentlyContinue
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            $AccessTokenDetails = [PSCustomObject]@{
                Name        = ''
                AuthMethods = @()
            }
            Write-LogMessage -Headers $User -API $APINAME -tenant $tenant -message "Token exception: $($ErrorMessage.NormalizedError_) " -Sev 'Error' -LogData $ErrorMessage
            $Success = $false
        }

        if ($AccessTokenDetails.Name) {
            # CIPP needs these to grant every other permission to itself, in this tenant and in clients.
            $BootstrapScopes = @('DelegatedPermissionGrant.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All', 'Directory.ReadWrite.All')
            $MissingBootstrapScopes = @(foreach ($Scope in $BootstrapScopes) { if ($AccessTokenDetails.Scope -notcontains $Scope) { $Scope } })
            if ($MissingBootstrapScopes.Count -gt 0) {
                $RefreshStep = if ($IsPrimaryPartner) { 'refresh your token in the Setup Wizard' } else { 'reconnect this partner tenant on the Partner Tenants page' }
                $ErrorMessages.Add("CIPP's sign-in is missing Microsoft Graph permissions it needs to manage its own access: $($MissingBootstrapScopes -join ', '). Add them as delegated permissions on the CIPP-SAM app registration, grant admin consent, then $RefreshStep.") | Out-Null
                $Links.Add([PSCustomObject]@{
                        Text = 'CIPP cannot manage its own permissions'
                        Href = 'https://docs.cipp.app/user-documentation/cipp/settings/permissions#cipp-cannot-manage-its-own-permissions'
                    }) | Out-Null
                $Success = $false
            }

            # Global Administrator, Privileged Role Administrator
            $GrantingRoles = @('62e90394-69f5-4237-9190-012177145e10', 'e8611ab8-c189-46e8-94e1-60213ab1f814')
            if (-not @($AccessTokenDetails.DirectoryRoles).Where({ $_ -in $GrantingRoles })) {
                $WarningMessages.Add('The account CIPP signs in as is not a Global Administrator or Privileged Role Administrator, so CIPP cannot grant its own permissions in your tenant.') | Out-Null
                $Links.Add([PSCustomObject]@{
                        Text = 'Permissions not granted in your tenant'
                        Href = 'https://docs.cipp.app/user-documentation/cipp/settings/permissions#permissions-not-granted-in-your-tenant'
                    }) | Out-Null
            }
        }

        if ($GraphToken) {
            $GraphPermissions = Get-CippSamPermissions
        }
        if ($env:MSI_SECRET) {
            try {
                $KV = Get-CippKeyVaultName
                $RefreshSecretName = if ($IsPrimaryPartner) { 'RefreshToken' } else { "partner-$PartnerTenantId" }
                $CurrentRefreshToken = if ($IsPrimaryPartner) { $env:RefreshToken } else { (Get-Item -Path "env:\$RefreshSecretName" -ErrorAction SilentlyContinue).Value }
                $KeyVaultRefresh = Get-CippKeyVaultSecret -VaultName $kv -Name $RefreshSecretName -AsPlainText
                if ($CurrentRefreshToken -and $CurrentRefreshToken -ne $KeyVaultRefresh) {
                    $Success = $false
                    $ErrorMessages.Add('Your refresh token does not match key vault, wait 30 minutes for the function app to update.') | Out-Null
                } else {
                    $Messages.Add('Your refresh token matches key vault.') | Out-Null
                }
            } catch {
                $ErrorMessage = Get-CippException -Exception $_
                Write-LogMessage -Headers $User -API $APINAME -tenant $tenant -message "Key vault exception: $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
            }
        } else {
            $Messages.Add('Your refresh token matches key vault.') | Out-Null
        }

        if ($AccessTokenDetails.Name -eq '') {
            $ErrorMessages.Add('Your refresh token is invalid, check for line breaks or missing characters.') | Out-Null
            $Success = $false
        } else {
            if ($AccessTokenDetails.Name -match 'CIPP' -or $AccessTokenDetails.UserPrincipalName -match 'CIPP' -or $AccessTokenDetails.Name -match 'Service' -or $AccessTokenDetails.UserPrincipalName -match 'Service') {
                $Messages.Add('You are running CIPP as a service account.') | Out-Null
            } else {
                $ErrorMessages.Add('You do not appear to be running CIPP as a service account.') | Out-Null
                $Success = $false
                $Links.Add([PSCustomObject]@{
                        Text = 'Creating the CIPP Service Account'
                        Href = 'https://docs.cipp.app/setup/installation/creating-the-cipp-service-account-gdap-ready'
                    }
                ) | Out-Null
            }

            if ($AccessTokenDetails.AuthMethods -contains 'mfa') {
                $Messages.Add('Your access token contains the MFA claim.') | Out-Null
            } else {
                $ErrorMessages.Add('Your access token does not contain the MFA claim, Refresh your SAM tokens.') | Out-Null

                $Success = $false
                $Links.Add([PSCustomObject]@{
                        Text = 'MFA Troubleshooting'
                        Href = 'https://docs.cipp.app/troubleshooting/troubleshooting#multi-factor-authentication-troubleshooting'
                    }
                ) | Out-Null
            }

            # Entra records the flow a refresh token was originally obtained through, and
            # Conditional Access re-evaluates it on every redemption - including the per-tenant
            # redemptions CIPP makes for GDAP. So a token family that began as a device code
            # login keeps tripping device code flow blocks (security defaults now enforces one)
            # in every customer tenant that has one, surfacing as a Conditional Access error on
            # ordinary Graph calls. The weekly token rotation cannot clear it: rotation reuses
            # the original authentication context rather than re-authenticating. Only a fresh
            # authorization code sign-in mints a clean family.
            # No access token claim records this, so read it from the partner tenant's
            # non-interactive sign-ins, which are the redemptions themselves.
            try {
                $SignInFilter = "appId eq '$($env:ApplicationID)' and signInEventTypes/any(t: t eq 'nonInteractiveUser')"
                $SamSignIns = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/auditLogs/signIns?api-version=beta&`$filter=$SignInFilter&`$top=10&`$select=createdDateTime,originalTransferMethod,authenticationProtocol" -tenantid $PartnerTenantId -NoAuthCheck $true -noPagination $true -ErrorAction Stop
                $DeviceCodeSignIn = $SamSignIns | Where-Object { $_.originalTransferMethod -eq 'deviceCodeFlow' -or $_.authenticationProtocol -eq 'deviceCode' } | Select-Object -First 1
                if ($DeviceCodeSignIn) {
                    $ErrorMessages.Add('Your refresh token came from a device code login and will fail Conditional Access in some tenants. Refresh your token in the Setup Wizard.') | Out-Null
                    $Success = $false
                } else {
                    $Messages.Add('Your refresh token is not from a device code login.') | Out-Null
                }
            } catch {
                # Reading sign-in logs needs AuditLog.Read.All and an Entra ID P1 licence. Not
                # having either is not an access check failure, it just leaves this unknown.
                $Messages.Add('Could not check for a device code login, this needs AuditLog.Read.All and Entra ID P1.') | Out-Null
            }
        }


        $MissingSamPermissions = $GraphPermissions.MissingPermissions
        if (($MissingSamPermissions.PSObject.Properties.Name | Measure-Object).Count -gt 0) {

            $MissingPermissions = foreach ($AppId in $MissingSamPermissions.PSObject.Properties.Name) {
                $ServicePrincipal = $GraphPermissions.UsedServicePrincipals | Where-Object -Property appId -EQ $AppId

                foreach ($Permission in $MissingSamPermissions.$AppId.applicationPermissions) {
                    [PSCustomObject]@{
                        Application  = $ServicePrincipal.displayName
                        Type         = 'Application'
                        PermissionId = $Permission.id
                        Permission   = $Permission.value
                    }
                }
                foreach ($Permission in $MissingSamPermissions.$AppId.delegatedPermissions) {
                    [PSCustomObject]@{
                        Application  = $ServicePrincipal.displayName
                        Type         = 'Delegated'
                        PermissionId = $Permission.id
                        Permission   = $Permission.value
                    }
                }
            }
            $Success = $false

            # Until now this only ever surfaced on the permissions page, so the only way to find
            # out that CIPP needs new consent was to go and look. Log it so it reaches the
            # notification pipeline like any other alert. Write-AlertMessage de-duplicates per
            # day, so a check that runs on every page load doesn't repeat itself.
            # Logged against the partner tenant - it's the CIPP application that needs consent,
            # not a customer's tenant.
            $MissingCount = ($MissingPermissions | Measure-Object).Count
            $MissingSummary = ($MissingPermissions | ForEach-Object { $_.Permission } | Sort-Object -Unique) -join ', '
            # Select-Object -First 1 because an empty TenantFilter makes Get-Tenants return every
            # tenant, which would otherwise land every domain in the alert's Tenant field.
            $PartnerTenant = Get-Tenants -TenantFilter $TenantFilter | Select-Object -First 1
            $AlertTenant = if ($PartnerTenant.defaultDomainName) { $PartnerTenant.defaultDomainName } else { 'None' }
            Write-AlertMessage -tenant $AlertTenant -tenantId $PartnerTenant.customerId -message "CIPP has $MissingCount new permission(s) to apply: $MissingSummary. Review and apply them under CIPP > Application Settings > Permissions."
        } else {
            $Messages.Add('You have all the required permissions.') | Out-Null
        }

        $ApplicationToken = Get-GraphToken -returnRefresh $true -SkipCache $true -AsApp $true -tenantid $PartnerTenantId
        $ApplicationTokenDetails = Read-JwtAccessDetails -Token $ApplicationToken.access_token -erroraction SilentlyContinue | Select-Object

        # The table records what CIPP asked for; the tokens show what the partner tenant actually granted.
        $GraphSamPermissions = $GraphPermissions.Permissions.'00000003-0000-0000-c000-000000000000'
        $TokenChecks = @(
            @{ Type = 'Application'; Label = 'application'; Wanted = $GraphSamPermissions.applicationPermissions.value; Granted = $ApplicationTokenDetails.Roles; Token = $ApplicationTokenDetails.AppId }
            @{ Type = 'Delegated'; Label = 'delegated'; Wanted = $GraphSamPermissions.delegatedPermissions.value; Granted = $AccessTokenDetails.Scope; Token = $AccessTokenDetails.AppId }
        )
        foreach ($Check in $TokenChecks) {
            if (-not $Check.Token -or -not $Check.Wanted) { continue }
            $Ungranted = @($Check.Wanted | Where-Object { $_ -and $_ -notin @('openid', 'profile', 'email', 'offline_access') -and $Check.Granted -notcontains $_ } | Sort-Object -Unique)
            if ($Ungranted.Count -gt 0) {
                $WarningMessages.Add("$($Ungranted.Count) Microsoft Graph $($Check.Label) permission(s) are not granted to CIPP-SAM in your tenant, so features that use them will fail.") | Out-Null
                foreach ($Permission in $Ungranted) { $UngrantedPermissions.Add([PSCustomObject]@{ Type = $Check.Type; Permission = $Permission }) }
            } else {
                $Messages.Add("All Microsoft Graph $($Check.Label) permissions are granted to CIPP-SAM in your tenant.") | Out-Null
            }
        }
        if ($UngrantedPermissions.Count -gt 0 -and $Links.Text -notcontains 'Permissions not granted in your tenant') {
            $Links.Add([PSCustomObject]@{
                    Text = 'Permissions not granted in your tenant'
                    Href = 'https://docs.cipp.app/user-documentation/cipp/settings/permissions#permissions-not-granted-in-your-tenant'
                }) | Out-Null
        }

        # CIPP auto-rotates the SAM app secret within 30 days of expiry (Start-UpdateTokensTimer).
        # Only warn when the credential stored in Key Vault (or DevSecrets) is inside that window -5 days. This should not happen. But sometimes it does.
        $RotationThresholdDays = 25
        $RotationCutoffUtc = (Get-Date).ToUniversalTime().AddDays($RotationThresholdDays)
        $NowUtc = (Get-Date).ToUniversalTime()
        $PlaceholderPattern = '^(LongApplicationId|AppSecret|RefreshToken|tenantId)$'

        try {
            $KvApplicationSecret = $null
            if ($env:MSI_SECRET) {
                $KV = Get-CippKeyVaultName
                $KvApplicationSecret = Get-CippKeyVaultSecret -VaultName $KV -Name 'ApplicationSecret' -AsPlainText
                if ($env:ApplicationSecret -and $KvApplicationSecret -and $env:ApplicationSecret -ne $KvApplicationSecret) {
                    $ErrorMessages.Add('Your application secret in memory does not match Key Vault, wait 30 minutes for the function app to update.') | Out-Null
                    $Success = $false
                }
            } elseif ($env:AzureWebJobsStorage -eq 'UseDevelopmentStorage=true' -or $env:NonLocalHostAzurite -eq 'true') {
                $DevSecretsTable = Get-CIPPTable -tablename 'DevSecrets'
                $DevSecret = Get-CIPPAzDataTableEntity @DevSecretsTable -Filter "PartitionKey eq 'Secret' and RowKey eq 'Secret'"
                $KvApplicationSecret = $DevSecret.ApplicationSecret
            } else {
                $KvApplicationSecret = $env:ApplicationSecret
            }

            if ($IsPrimaryPartner -and $env:ApplicationID -and $KvApplicationSecret -and $KvApplicationSecret -notmatch $PlaceholderPattern) {
                # The app registration only exists in the primary partner tenant
                $AppRegistration = New-GraphGetRequest -uri "https://graph.microsoft.com/v1.0/applications(appId='$($env:ApplicationID)')?`$select=passwordCredentials" -NoAuthCheck $true -AsApp $true -ErrorAction Stop
                $PasswordCredentials = @($AppRegistration.passwordCredentials)

                # Graph hint is the first three characters of the secret value.
                $StoredCredential = $PasswordCredentials | Where-Object {
                    $_.hint -and $KvApplicationSecret.StartsWith($_.hint, [System.StringComparison]::OrdinalIgnoreCase)
                } | Select-Object -First 1

                if ($StoredCredential) {
                    $SecretExpiryUtc = [DateTime]::SpecifyKind([DateTime]$StoredCredential.endDateTime, [DateTimeKind]::Utc)
                    if ($SecretExpiryUtc -lt $NowUtc) {
                        $ErrorMessages.Add("The application secret stored in Key Vault expired on $($SecretExpiryUtc.ToString('yyyy-MM-dd')).") | Out-Null
                        $Success = $false
                    } elseif ($SecretExpiryUtc -lt $RotationCutoffUtc) {
                        $DaysRemaining = [Math]::Ceiling(($SecretExpiryUtc - $NowUtc).TotalDays)
                        $ErrorMessages.Add("The application secret stored in Key Vault expires in $DaysRemaining days ($($SecretExpiryUtc.ToString('yyyy-MM-dd'))).") | Out-Null
                        $Success = $false
                    }
                }
            }
        } catch {
            $Messages.Add('Could not verify the application secret stored in Key Vault.') | Out-Null
        }

        $LastUpdate = [DateTime]::SpecifyKind($GraphPermissions.Timestamp.ToString('yyyy-MM-ddTHH:mm:ssZ'), [DateTimeKind]::Utc)
        $CpvTable = Get-CippTable -tablename 'cpvtenants'
        $CpvRefresh = Get-CippAzDataTableEntity @CpvTable -Filter "PartitionKey eq 'Tenant'"
        $TenantList = Get-Tenants -IncludeErrors | Where-Object {
            $_.customerId -ne $env:TenantID -and $_.Excluded -eq $false -and $_.isPartnerTenantRow -ne $true -and
            (($_.partnerTenantId ?? $env:TenantID) -eq $PartnerTenantId)
        }
        $CPVRefreshList = [System.Collections.Generic.List[object]]::new()
        $CPVSuccess = $true
        foreach ($Tenant in $TenantList) {
            $CpvRow = $CpvRefresh | Where-Object { $_.RowKey -eq $Tenant.customerId }
            $LastRefresh = $CpvRow.Timestamp.DateTime
            # Timestamp is rewritten even on failed runs, so freshness alone hides a broken tenant.
            if ($LastRefresh -lt $LastUpdate -or $CpvRow.LastStatus -eq 'Failed') {
                $CPVSuccess = $false
                $CPVRefreshList.Add([PSCustomObject]@{
                        CustomerId        = $Tenant.customerId
                        DisplayName       = $Tenant.displayName
                        DefaultDomainName = $Tenant.DefaultDomainName
                        LastRefresh       = $LastRefresh
                        LastStatus        = $CpvRow.LastStatus
                        LastError         = $CpvRow.LastError
                    })
            }
        }
        if (!$CPVSuccess) {
            $ErrorMessages.Add('Some tenants need a CPV refresh.') | Out-Null
            $Success = $false
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -Headers $User -API $APINAME -message "Permissions check failed: $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
        $ErrorMessages.Add("We could not connect to the API to retrieve the permissions. There might be a problem with the secure application model configuration. The returned error is: $($ErrorMessage.NormalizedError)") | Out-Null

        try {
            $MFAServicePolicy = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/policies/mfaServicePolicy' -tenantid $PartnerTenantId -AsApp $true -NoAuthCheck $true
            if ($MFAServicePolicy.rememberMfaOnTrustedDevice.isEnabled -eq $true -and $MFAServicePolicy.rememberMfaOnTrustedDevice.allowedNumberOfDays -gt 0) {
                $ErrorMessages.Add("MFA Service Policy has a session lifetime of $($MFAServicePolicy.rememberMfaOnTrustedDevice.allowedNumberOfDays) days. This may cause authentication issues for your service account.") | Out-Null
                $Links.Add([PSCustomObject]@{
                        Text = 'Troubleshooting'
                        Href = 'https://docs.cipp.app/troubleshooting/troubleshooting#multi-factor-authentication-troubleshooting'
                    }
                ) | Out-Null
            }
        } catch {}

        $Success = $false
    }

    if ($Success -eq $true) {
        $Messages.Add('No service account issues have been found. CIPP is ready for use.') | Out-Null
    }

    # Always surface the configured app id when present, even when no token could be
    # obtained - its presence tells the UI that setup completed.
    if (-not $AccessTokenDetails.AppId -and $env:ApplicationID -and $env:ApplicationID -notmatch '^(LongApplicationId|AppSecret|RefreshToken|tenantId)$') {
        $AccessTokenDetails | Add-Member -MemberType NoteProperty -Name 'AppId' -Value "$env:ApplicationID" -Force
        if (-not $AccessTokenDetails.AppName) {
            $AccessTokenDetails | Add-Member -MemberType NoteProperty -Name 'AppName' -Value 'CIPP-SAM' -Force
        }
    }

    $AccessCheck = [PSCustomObject]@{
        AccessTokenDetails      = $AccessTokenDetails
        ApplicationTokenDetails = $ApplicationTokenDetails
        Messages                = @($Messages)
        ErrorMessages           = @($ErrorMessages)
        WarningMessages         = @($WarningMessages)
        UngrantedPermissions    = @($UngrantedPermissions)
        MissingPermissions      = @($MissingPermissions)
        CPVRefreshList          = @($CPVRefreshList)
        Links                   = @($Links)
        Success                 = $Success
    }

    $Table = Get-CIPPTable -TableName AccessChecks
    $CacheRowKey = if ($IsPrimaryPartner) { 'AccessPermissions' } else { "AccessPermissions-$PartnerTenantId" }
    $Data = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'AccessCheck' and RowKey eq '$CacheRowKey'"
    if ($Data) {
        $Data.Data = [string](ConvertTo-Json -InputObject $AccessCheck -Depth 10 -Compress)
    } else {
        $Data = @{
            PartitionKey = 'AccessCheck'
            RowKey       = $CacheRowKey
            Data         = [string](ConvertTo-Json -InputObject $AccessCheck -Depth 10 -Compress)
        }
    }
    try {
        Add-CIPPAzDataTableEntity @Table -Entity $Data -Force
    } catch {}

    return $AccessCheck
}
