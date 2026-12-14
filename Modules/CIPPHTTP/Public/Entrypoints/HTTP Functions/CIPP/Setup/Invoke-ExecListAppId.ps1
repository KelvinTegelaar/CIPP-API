function Invoke-ExecListAppId {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.AppSettings.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    Get-CIPPAuthentication
    $ResponseURL = if ($Request.headers.'x-ms-original-url') {
        "$(($Request.headers.'x-ms-original-url').replace('/api/ExecListAppId','/api/ExecSAMSetup'))"
    } else {
        $origin = $Request.headers.origin ?? $Request.headers.referer?.TrimEnd('/')
        "$origin/api/ExecSAMSetup"
    }
    #make sure we get the very latest version of the appid from kv:
    # Only overwrite the env vars with real values - $env:ApplicationID is the
    # process-wide "setup complete" signal, so assigning $null (missing row) removes
    # it and assigning an error string makes a broken instance look configured. Fresh
    # deployments seed the vault with the deployment template's placeholder values
    # rather than leaving the secrets absent, so a credential the setup wizard has not
    # written yet reads back as 'LongApplicationId' instead of 404-ing - those count as
    # unset too. Same placeholder set as Get-CIPPAuthentication.
    $PlaceholderPattern = '^(LongApplicationId|AppSecret|RefreshToken|tenantId)$'
    if ($env:AzureWebJobsStorage -eq 'UseDevelopmentStorage=true' -or $env:NonLocalHostAzurite -eq 'true') {
        $DevSecretsTable = Get-CIPPTable -tablename 'DevSecrets'
        $Secret = Get-CIPPAzDataTableEntity @DevSecretsTable -Filter "PartitionKey eq 'Secret' and RowKey eq 'Secret'"
        if ($Secret.ApplicationID -and $Secret.ApplicationID -notmatch $PlaceholderPattern) { $env:ApplicationID = $Secret.ApplicationID }
        if ($Secret.TenantID -and $Secret.TenantID -notmatch $PlaceholderPattern) { $env:TenantID = $Secret.TenantID }
    } else {
        $keyvaultname = Get-CippKeyVaultName
        try {
            $ApplicationID = (Get-CippKeyVaultSecret -AsPlainText -VaultName $keyvaultname -Name 'ApplicationID')
            $TenantID = (Get-CippKeyVaultSecret -AsPlainText -VaultName $keyvaultname -Name 'TenantID')
            if ($ApplicationID -and $ApplicationID -notmatch $PlaceholderPattern) { $env:ApplicationID = $ApplicationID }
            if ($TenantID -and $TenantID -notmatch $PlaceholderPattern) { $env:TenantID = $TenantID }
            Write-Information "Retrieving secrets from KeyVault: $keyvaultname. The AppId is $($env:ApplicationID) and the TenantId is $($env:TenantID)"
        } catch {
            Write-Information "Retrieving secrets from KeyVault: $keyvaultname. The AppId is $($env:ApplicationID) and the TenantId is $($env:TenantID)"
            Write-LogMessage -message "Failed to retrieve secrets from KeyVault: $keyvaultname" -LogData (Get-CippException -Exception $_) -Sev 'Error'
        }
    }

    # Get organization info and authenticated user using bulk request
    $AuthenticatedUserDisplayName = $null
    $AuthenticatedUserPrincipalName = $null
    $OrgInfo = $null
    try {
        $BulkRequests = @(
            @{
                id     = 'organization'
                url    = '/organization?$select=displayName,partnerTenantType'
                method = 'GET'
            },
            @{
                id     = 'me'
                url    = '/me?$select=displayName,userPrincipalName'
                method = 'GET'
            }
            @{
                id     = 'application'
                url    = "/applications(appId='$($env:ApplicationID)')?`$select=id,web"
                method = 'GET'
            }
        )

        $BulkResponse = New-GraphBulkRequest -Requests $BulkRequests -tenantid $env:TenantID -NoAuthCheck $true
        $OrgResponse = $BulkResponse | Where-Object { $_.id -eq 'organization' }
        $MeResponse = $BulkResponse | Where-Object { $_.id -eq 'me' }
        $AppResponse = $BulkResponse | Where-Object { $_.id -eq 'application' }
        if ($MeResponse.body) {
            $AuthenticatedUserDisplayName = $MeResponse.body.displayName
            $AuthenticatedUserPrincipalName = $MeResponse.body.userPrincipalName
        }
        if ($OrgResponse.body.value -and $OrgResponse.body.value.Count -gt 0) {
            $OrgInfo = $OrgResponse.body.value[0]
        }

        if ($AppResponse.body) {
            $AppWeb = $AppResponse.body.web
            if ($AppWeb.redirectUris) {
                # construct new redirect uri with current origin
                $URL = if ($Request.headers.'x-ms-original-url') {
                    ($Request.headers.'x-ms-original-url').split('/api') | Select-Object -First 1
                } else {
                    $Request.headers.origin ?? $Request.headers.referer?.TrimEnd('/')
                }
                $NewRedirectUri = "$($URL)/authredirect"
                $NewAuthCallbackUri = "$($URL)/.auth/callback"
                $MissingUris = @($NewRedirectUri, $NewAuthCallbackUri) | Where-Object { $AppWeb.redirectUris -notcontains $_ }
                $UpdateRegistration = $MissingUris.Count -gt 0
                if ($UpdateRegistration) {
                    try {
                        Assert-CippTenantAccess -Request $Request -TenantFilter 'AllTenants' -RequiredPermission 'CIPP.AppSettings.ReadWrite'
                    } catch {
                        $UpdateRegistration = $false
                        Write-Information 'Redirect URIs not updated: no role of the caller holds CIPP.AppSettings.ReadWrite for all tenants.'
                    }
                }
                if ($UpdateRegistration) {
                    try {
                        $RedirectUris = [system.collections.generic.list[string]]::new()
                        $AppWeb.redirectUris | ForEach-Object { $RedirectUris.Add($_) }
                        $MissingUris | ForEach-Object { $RedirectUris.Add($_) }
                        $AppUpdateBody = @{
                            web = @{
                                redirectUris = $RedirectUris
                            }
                        } | ConvertTo-Json -Depth 10
                        $null = New-GraphPOSTRequest -type PATCH -Uri "https://graph.microsoft.com/v1.0/applications/$($AppResponse.body.id)" -Body $AppUpdateBody -tenantid $env:TenantID -NoAuthCheck $true
                        Write-LogMessage -message "Updated redirect URIs for application $($env:ApplicationID) to include $NewRedirectUri" -Sev 'Info'
                    } catch {
                        Write-LogMessage -message "Failed to update redirect URIs for application $($env:ApplicationID)" -LogData (Get-CippException -Exception $_) -sev 'Warning'
                    }
                }
            }
        }
    } catch {
        Write-LogMessage -message 'Failed to retrieve organization info and authenticated user' -LogData (Get-CippException -Exception $_) -sev 'Warning'
    }

    $Results = @{
        applicationId                  = $env:ApplicationID
        tenantId                       = $env:TenantID
        orgName                        = $OrgInfo.displayName
        authenticatedUserDisplayName   = $AuthenticatedUserDisplayName
        authenticatedUserPrincipalName = $AuthenticatedUserPrincipalName
        isPartnerTenant                = !!$OrgInfo.partnerTenantType
        partnerTenantType              = $OrgInfo.partnerTenantType
        refreshUrl                     = "https://login.microsoftonline.com/$env:TenantID/oauth2/v2.0/authorize?client_id=$env:ApplicationID&response_type=code&redirect_uri=$ResponseURL&response_mode=query&scope=https%3A%2F%2Fgraph.microsoft.com%2F.default+offline_access+profile+openid&state=1&prompt=select_account"
    }
    return [HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Body       = $Results
    }

}
