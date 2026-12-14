function Get-GraphTokenRequest {
    <#
    .SYNOPSIS
        Builds the token request Get-GraphToken sends for one tenant: the form body, and the shared cache key the token is
        stored under (built after the credentials load, which may set $env:ApplicationID).
    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding()]
    param(
        $tenantid,
        $scope,
        $AsApp,
        $AppID,
        $AppSecret,
        [switch]$UseCertificate
    )
    if (!$env:SetFromProfile) { $CIPPAuth = Get-CIPPAuthentication; Write-Information 'Could not get Refreshtoken from environment variable. Reloading token.' }
    $ConfigTable = Get-CippTable -tablename 'Config'
    $Filter = "PartitionKey eq 'AppCache' and RowKey eq 'AppCache'"
    $AppCache = Get-CIPPAzDataTableEntity @ConfigTable -Filter $Filter
    #force auth update is appId is not the same as the one in the environment variable.
    if ($AppCache.ApplicationId -and $env:ApplicationID -ne $AppCache.ApplicationId) {
        $CIPPAuth = Get-CIPPAuthentication          # reload creds from KV (source of truth)
        if ($env:ApplicationID -and $env:ApplicationID -ne $AppCache.ApplicationId) {
            # KV and AppCache genuinely diverged — reconcile the marker to KV so we
            # don't reload on every subsequent token call.
            Write-Information "AppCache ApplicationId ($($AppCache.ApplicationId)) differs from KV ($env:ApplicationID); reconciling AppCache."
            $null = Add-CIPPAzDataTableEntity @ConfigTable -Entity @{
                PartitionKey = 'AppCache'; RowKey = 'AppCache'; ApplicationId = "$env:ApplicationID"
            } -Force
        }
    }
    # Same ApplicationId but rotated secret, new refresh token or changed auth mode: writers bump
    # CredentialVersion (Set-CIPPCredentialVersion) and every other runspace reloads here.
    if ($AppCache.CredentialVersion -and $env:CIPPCredentialVersion -ne $AppCache.CredentialVersion) {
        $CIPPAuth = Get-CIPPAuthentication
        $env:CIPPCredentialVersion = [string]$AppCache.CredentialVersion
    }
    $refreshToken = $env:RefreshToken
    #Get list of tenants that have 'directTenant' set to true
    #get directtenants directly from table, avoid get-tenants due to performance issues
    $TenantsTable = Get-CippTable -tablename 'Tenants'
    $Filter = "PartitionKey eq 'Tenants' and delegatedPrivilegeStatus eq 'directTenant'"
    $ClientType = Get-CIPPAzDataTableEntity @TenantsTable -Filter $Filter | Where-Object { $_.customerId -eq $tenantid -or $_.defaultDomainName -eq $tenantid }
    if ($tenantid -ne $env:TenantID -and $clientType.delegatedPrivilegeStatus -eq 'directTenant') {
        Write-Information "Using direct tenant refresh token for $($clientType.customerId)"
        $ClientRefreshToken = Get-Item -Path "env:\$($clientType.customerId)" -ErrorAction SilentlyContinue

        if ($null -eq $ClientRefreshToken) {
            # Lazy load the refresh token from Key Vault only when needed
            Write-Information "Fetching refresh token for direct tenant $($clientType.customerId) from Key Vault"
            try {
                if ($env:AzureWebJobsStorage -eq 'UseDevelopmentStorage=true' -or $env:NonLocalHostAzurite -eq 'true') {
                    # Development environment - get from table storage
                    $Table = Get-CIPPTable -tablename 'DevSecrets'
                    $Secret = Get-AzDataTableEntity @Table -Filter "PartitionKey eq 'Secret' and RowKey eq 'Secret'"
                    $secretname = $clientType.customerId -replace '-', '_'
                    if ($Secret.$secretname) {
                        Set-Item -Path "env:\$($clientType.customerId)" -Value $Secret.$secretname -Force
                        $ClientRefreshToken = Get-Item -Path "env:\$($clientType.customerId)" -ErrorAction SilentlyContinue
                    }
                } else {
                    # Production environment - get from Key Vault
                    $keyvaultname = Get-CippKeyVaultName
                    $secret = Get-CippKeyVaultSecret -VaultName $keyvaultname -Name $clientType.customerId -AsPlainText -ErrorAction Stop
                    if ($secret) {
                        Set-Item -Path "env:\$($clientType.customerId)" -Value $secret -Force
                        $ClientRefreshToken = Get-Item -Path "env:\$($clientType.customerId)" -ErrorAction SilentlyContinue
                    }
                }
            } catch {
                Write-Information "Failed to retrieve refresh token for direct tenant $($clientType.customerId): $($_.Exception.Message)"
            }
        }

        $refreshToken = $ClientRefreshToken.Value
    } elseif ($tenantid -ne $env:TenantID) {
        # Multi-partner: use the owning partner's refresh token. No-op while the flag is off.
        $OwningPartner = Resolve-CIPPOwningPartner -TenantFilter $tenantid
        if ($OwningPartner -ne $env:TenantID) {
            $PartnerRefreshToken = Get-CIPPPartnerRefreshToken -PartnerTenantId $OwningPartner
            if ($PartnerRefreshToken) {
                Write-Information "Using refresh token of partner tenant $OwningPartner for $tenantid"
                $refreshToken = $PartnerRefreshToken
            } else {
                Write-Information "No refresh token stored for partner tenant $OwningPartner - falling back to the primary partner token for $tenantid"
            }
        }
    }

    $AuthBody = @{
        client_id     = $env:ApplicationID
        client_secret = $env:ApplicationSecret
        scope         = $Scope
        refresh_token = $refreshToken
        grant_type    = 'refresh_token'
    }
    if ($asApp -eq $true) {
        $AuthBody = @{
            client_id     = $env:ApplicationID
            client_secret = $env:ApplicationSecret
            scope         = $Scope
            grant_type    = 'client_credentials'
        }
    }

    if ($null -ne $AppID -and $null -ne $refreshToken) {
        $AuthBody = @{
            client_id     = $appid
            refresh_token = $refreshToken
            scope         = $Scope
            grant_type    = 'refresh_token'
        }
    }

    if ($null -ne $AppID -and $null -ne $AppSecret) {
        $AuthBody = @{
            client_id     = $AppID
            client_secret = $AppSecret
            scope         = $Scope
            grant_type    = 'client_credentials'
        }
    }

    $CacheKey = if ($null -ne ('CIPP.CIPPTokenCache' -as [type])) {
        $CacheClientId = if ($AppID) { [string]$AppID } else { [string]$env:ApplicationID }
        $GrantType = if ($asApp -eq $true -or ($null -ne $AppID -and $null -ne $AppSecret)) { 'client_credentials' } else { 'refresh_token' }
        if ($UseCertificate -eq $true) { $GrantType = "${GrantType}_certificate" }
        [CIPP.CIPPTokenCache]::BuildKey([string]$tenantid, [string]$scope, [bool]$asApp, $CacheClientId, $GrantType)
    }
    @{ Body = $AuthBody; CacheKey = $CacheKey }
}
