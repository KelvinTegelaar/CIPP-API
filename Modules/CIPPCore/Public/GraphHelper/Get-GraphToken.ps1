function Get-GraphToken {
    <#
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
        $refreshToken,
        $ReturnRefresh,
        $SkipCache,
        [switch]$UseCertificate
    )
    if (!$scope) { $scope = 'https://graph.microsoft.com/.default' }
    if (!$tenantid) { $tenantid = $env:TenantID }

    # Certificate-exclusive auth: force the SAM certificate for CIPP's own SAM app tokens (app-only and
    # delegated). Scoped to the SAM app - explicit $AppID/$AppSecret callers use their own credentials.
    if ([System.Environment]::GetEnvironmentVariable('CertificateAuthMode') -and -not $AppID -and -not $AppSecret) {
        $UseCertificate = $true
    }

    $UseSharedTokenCache = ($SkipCache -ne $true) -and ($null -ne ('CIPP.CIPPTokenCache' -as [type]))

    # ── Fast path: check shared .NET token cache before any table lookups ──
    if ($UseSharedTokenCache) {
        $CacheClientId = if ($AppID) { [string]$AppID } else { [string]$env:ApplicationID }
        $GrantType = if ($asApp -eq $true -or ($null -ne $AppID -and $null -ne $AppSecret)) { 'client_credentials' } else { 'refresh_token' }
        if ($UseCertificate -eq $true) { $GrantType = "${GrantType}_certificate" }
        $SharedTokenCacheKey = [CIPP.CIPPTokenCache]::BuildKey([string]$tenantid, [string]$scope, [bool]$asApp, $CacheClientId, $GrantType)
        $SharedCacheEntry = [CIPP.CIPPTokenCache]::Lookup($SharedTokenCacheKey, 120)
        if ($SharedCacheEntry.Found -and -not [string]::IsNullOrWhiteSpace($SharedCacheEntry.TokenPayloadJson)) {
            try {
                $AccessToken = $SharedCacheEntry.TokenPayloadJson | ConvertFrom-Json -ErrorAction Stop
                if ($ReturnRefresh) { return $AccessToken }
                return @{ Authorization = "Bearer $($AccessToken.access_token)" }
            } catch {
                [CIPP.CIPPTokenCache]::Remove($SharedTokenCacheKey)
            }
        }
        $CachedFailure = [CIPP.CIPPTokenCache]::Lookup("$SharedTokenCacheKey|failed", 0)
        if ($CachedFailure.Found) { throw "Could not get token: $($CachedFailure.TokenPayloadJson)" }
    }

    # ── Slow path: need a new token — do table lookups + token acquisition ──
    # Acquire per-key lock to prevent thundering herd (multiple runspaces
    # all missing cache and independently fetching the same token).
    $LockAcquired = $false
    if ($UseSharedTokenCache -and $SharedTokenCacheKey) {
        $LockAcquired = [CIPP.CIPPTokenCache]::AcquireLock($SharedTokenCacheKey, 30000)
        if ($LockAcquired) {
            # Double-check: another thread may have stored the token while we waited
            $SharedCacheEntry = [CIPP.CIPPTokenCache]::Lookup($SharedTokenCacheKey, 120)
            if ($SharedCacheEntry.Found -and -not [string]::IsNullOrWhiteSpace($SharedCacheEntry.TokenPayloadJson)) {
                try {
                    $AccessToken = $SharedCacheEntry.TokenPayloadJson | ConvertFrom-Json -ErrorAction Stop
                    [CIPP.CIPPTokenCache]::ReleaseLock($SharedTokenCacheKey)
                    $LockAcquired = $false
                    if ($ReturnRefresh) { return $AccessToken }
                    return @{ Authorization = "Bearer $($AccessToken.access_token)" }
                } catch {
                    [CIPP.CIPPTokenCache]::Remove($SharedTokenCacheKey)
                }
            }
            $CachedFailure = [CIPP.CIPPTokenCache]::Lookup("$SharedTokenCacheKey|failed", 0)
            if ($CachedFailure.Found) {
                [CIPP.CIPPTokenCache]::ReleaseLock($SharedTokenCacheKey)
                $LockAcquired = $false
                throw "Could not get token: $($CachedFailure.TokenPayloadJson)"
            }
        }
    }
    try {
        $TokenRequest = Get-GraphTokenRequest -tenantid $tenantid -scope $scope -AsApp $AsApp -AppID $AppID -AppSecret $AppSecret -UseCertificate:($UseCertificate -eq $true)
        $AuthBody = $TokenRequest.Body
        if ($UseSharedTokenCache) { $SharedTokenCacheKey = $TokenRequest.CacheKey }

        try {
            if ($UseCertificate -eq $true) {
                $SAMCert = Get-CIPPSAMCertificate -ErrorAction Stop
                if (-not $SAMCert) { throw 'No SAM certificate available. Run Update-CIPPSAMCertificate to create one.' }
            }
            for ($CertAttempt = 1; $CertAttempt -le 2; $CertAttempt++) {
                try {
                    if ($UseCertificate -eq $true -and $AuthBody.grant_type -eq 'client_credentials') {
                        # App-only with certificate: use the dedicated cert token function
                        # (has its own cache under the same key and the AADSTS700027 retry)
                        $AccessToken = Get-GraphTokenFromCert -TenantId $tenantid -AppId $AuthBody.client_id -Scope $scope -Certificate $SAMCert.Certificate -SkipCache:($SkipCache -eq $true) -ErrorAction Stop
                        if (-not $AccessToken.access_token) { throw "Could not get a token using the SAM certificate for $tenantid" }
                    } else {
                        if ($UseCertificate -eq $true) {
                            # Delegated with certificate: authenticate the app with a signed assertion
                            # instead of the client secret; the refresh token still provides user context
                            $null = $AuthBody.Remove('client_secret')
                            $AuthBody.client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
                            $AuthBody.client_assertion = New-CIPPCertificateAssertion -TenantId $tenantid -AppId $AuthBody.client_id -Certificate $SAMCert.Certificate
                        }
                        $AccessToken = (Invoke-CIPPRestMethod -Method post -Uri "https://login.microsoftonline.com/$($tenantid)/oauth2/v2.0/token" -Body $Authbody -ContentType 'application/x-www-form-urlencoded' -ErrorAction Stop)
                    }
                    if ($CertAttempt -gt 1 -and $SAMCert.PfxBase64) {
                        Update-CIPPSAMCertificateEnvCache -Name 'SAMCertificate' -PfxBase64 $SAMCert.PfxBase64
                    }
                    break
                } catch {
                    # A cached certificate may no longer be registered on the app: retry once with the stored one.
                    $TokenError = $_
                    if ($UseCertificate -ne $true -or $CertAttempt -gt 1 -or "$($TokenError.ErrorDetails.Message) $($TokenError.Exception.Message)" -notmatch 'AADSTS700027') { throw $TokenError }
                    $StoredCert = try { Get-CIPPSAMCertificate -SkipCache -ErrorAction Stop } catch { $null }
                    if (-not $StoredCert -or $StoredCert.Thumbprint -eq $SAMCert.Thumbprint) { throw $TokenError }
                    $SAMCert = $StoredCert
                }
            }
            if ($null -eq $AccessToken.expires_on -and $AccessToken.expires_in) {
                $ExpiresOn = [int](Get-Date -UFormat %s -Millisecond 0) + $AccessToken.expires_in
                $AccessToken.PSObject.Properties.Remove('expires_on')
                $AccessToken.PSObject.Properties.Add([psnoteproperty]::new('expires_on', $ExpiresOn))
            }

            if ($UseSharedTokenCache -and $SharedTokenCacheKey) {
                try {
                    $TokenPayloadJson = $AccessToken | ConvertTo-Json -Depth 20 -Compress
                    [CIPP.CIPPTokenCache]::Store($SharedTokenCacheKey, $TokenPayloadJson, [int64]$AccessToken.expires_on)
                } catch {
                    # Ignore shared cache write failures
                }
            }

            if ($ReturnRefresh) { return $AccessToken }
            return @{ Authorization = "Bearer $($AccessToken.access_token)" }
        } catch {
            # Track consecutive Graph API failures
            $TenantsTable = Get-CippTable -tablename Tenants
            $Filter = "PartitionKey eq 'Tenants' and (defaultDomainName eq '{0}' or customerId eq '{0}')" -f $tenantid
            $Tenant = Get-CIPPAzDataTableEntity @TenantsTable -Filter $Filter
            if (!$Tenant.RowKey) {
                $donotset = $true
                $Tenant = [pscustomobject]@{
                    LastGraphTokenError = ''
                    LastGraphError      = ''
                    PartitionKey        = 'TenantFailed'
                    RowKey              = 'Failed'
                }
            }
            $Tenant.LastGraphError = if ( $_.ErrorDetails.Message) {
                if (Test-Json $_.ErrorDetails.Message -ErrorAction SilentlyContinue) {
                    $msg = $_.ErrorDetails.Message | ConvertFrom-Json
                    "$($msg.error):$($msg.error_description)"
                } else {
                    "$($_.ErrorDetails.Message)"
                }
            } else {
                $_.Exception.Message
            }

            if (!$donotset) { Update-AzDataTableEntity -Force @TenantsTable -Entity $Tenant }
            # Errors that only an admin can fix: fail fast for 30 min instead of re-asking Entra on every call.
            # An invalid client secret (7000215) is the exception: a freshly rotated secret returns it
            # while Entra replicates, so it is only held for a minute.
            if ($UseSharedTokenCache -and $SharedTokenCacheKey -and $Tenant.LastGraphError -match 'AADSTS(7000215|7000222|700082|9002313|50173|700016|7000229|500014|500011|90002|50020|65001|50076|50079|53003)\b') {
                $FailureTtl = if ($Tenant.LastGraphError -match 'AADSTS7000215\b') { 60 } else { 1800 }
                [CIPP.CIPPTokenCache]::Store("$SharedTokenCacheKey|failed", [string]$Tenant.LastGraphError, [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $FailureTtl)
            }
            throw "Could not get token: $($Tenant.LastGraphError)"
        }
    } finally {
        # Always release the per-key lock if we acquired it
        if ($LockAcquired -and $SharedTokenCacheKey) {
            [CIPP.CIPPTokenCache]::ReleaseLock($SharedTokenCacheKey)
        }
    }
}
