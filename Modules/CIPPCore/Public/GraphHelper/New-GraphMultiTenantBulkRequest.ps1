function New-GraphMultiTenantBulkRequest {
    <#
    .SYNOPSIS
        Sends one Graph $batch per tenant, concurrently across tenants, in a single call.
    .DESCRIPTION
        Each item is @{ TenantFilter; Requests = @(@{ id; method; url; body; headers }) }. A tenant with more than
        20 requests is split into several batches. Returns one [pscustomobject]@{ TenantFilter; Responses; Error }
        per item, in input order. Error is set when the tenant's token or batch POST failed.

        The batch POST is retried on 429/5xx. Sub-request statuses are left to the caller, with no per-item retry
        or paging, because some callers must not retry a sub-request 429 (an audit search 429 is a full search cap).
        Callers pass tenants already scoped by Get-Tenants; there is no per-tenant authorisation check.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$TenantRequests,
        [bool]$AsApp = $true,
        $Scope,
        [ValidateSet('v1.0', 'beta')][string]$Version = 'beta',
        [int]$MaxConcurrency = 16,
        [int]$MaxRetries = 2
    )

    $Url = "https://graph.microsoft.com/$Version/`$batch"
    $UserAgent = Get-CippUserAgent
    $Results = [System.Collections.Generic.List[object]]::new()
    $Requests = [System.Collections.Generic.List[CIPP.CIPPConcurrentRequest]]::new()
    $Owners = [System.Collections.Generic.List[object]]::new()
    $StopToken = $PSCmdlet.PipelineStopToken ?? $global:CraftPipelineStopToken

    # A cold token takes Entra ~2 s, so every uncached tenant's token is fetched at once and stored in the shared cache,
    # where the Get-GraphToken calls below find it. A failed fetch is left to Get-GraphToken, which records and caches it.
    if ($null -ne ('CIPP.CIPPTokenCache' -as [type])) {
        $TokenScope = $Scope ?? 'https://graph.microsoft.com/.default'
        $UseCertificate = [bool][System.Environment]::GetEnvironmentVariable('CertificateAuthMode')
        $GrantType = '{0}{1}' -f $(if ($AsApp) { 'client_credentials' } else { 'refresh_token' }), $(if ($UseCertificate) { '_certificate' })
        $SAMCert = if ($UseCertificate) { try { Get-CIPPSAMCertificate -ErrorAction Stop } catch { $null } }
        $TokenKeys = [System.Collections.Generic.List[string]]::new()
        $TokenFetches = [System.Collections.Generic.List[CIPP.CIPPConcurrentRequest]]::new()
        $Seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Item in $TenantRequests) {
            $Tenant = [string]$Item.TenantFilter
            if (@($Item.Requests).Count -eq 0 -or -not $Seen.Add($Tenant)) { continue }
            # The key Get-GraphToken checks first; a miss here can still be a hit under the key built once credentials load
            $Key = [CIPP.CIPPTokenCache]::BuildKey($Tenant, $TokenScope, [bool]$AsApp, [string]$env:ApplicationID, $GrantType)
            if ([CIPP.CIPPTokenCache]::Lookup($Key, 120).Found -or [CIPP.CIPPTokenCache]::Lookup("$Key|failed", 0).Found) { continue }
            if ($UseCertificate -and -not $SAMCert) { continue }
            try {
                $TokenRequest = Get-GraphTokenRequest -tenantid $Tenant -scope $TokenScope -AsApp $AsApp -UseCertificate:$UseCertificate
            } catch {
                continue
            }
            $Key = $TokenRequest.CacheKey
            if ([CIPP.CIPPTokenCache]::Lookup($Key, 120).Found -or [CIPP.CIPPTokenCache]::Lookup("$Key|failed", 0).Found) { continue }
            $Form = $TokenRequest.Body
            if ($UseCertificate) {
                $null = $Form.Remove('client_secret')
                $Form.client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
                $Form.client_assertion = New-CIPPCertificateAssertion -TenantId $Tenant -AppId $Form.client_id -Certificate $SAMCert.Certificate
            }
            $Fetch = [CIPP.CIPPConcurrentRequest]::new()
            $Fetch.Uri = "https://login.microsoftonline.com/$Tenant/oauth2/v2.0/token"
            $Fetch.Method = 'POST'
            $Fetch.ContentType = 'application/x-www-form-urlencoded'
            $Fetch.Body = [string]::Join('&', [string[]]@(foreach ($Pair in $Form.GetEnumerator()) { '{0}={1}' -f $Pair.Key, [uri]::EscapeDataString([string]$Pair.Value) }))
            $TokenFetches.Add($Fetch)
            $TokenKeys.Add($Key)
        }
        if ($TokenFetches.Count -gt 0) {
            foreach ($Fetched in [CIPP.CIPPRestClient]::SendConcurrent($TokenFetches, $MaxConcurrency, $MaxRetries, $StopToken)) {
                if (-not $Fetched.IsSuccess) { continue }
                try {
                    $Token = [CIPP.CippJson]::ConvertFromResponse($Fetched.Result)
                    if (-not $Token.access_token) { continue }
                    $ExpiresOn = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + [int64]$Token.expires_in
                    $Token.PSObject.Properties.Add([psnoteproperty]::new('expires_on', $ExpiresOn))
                    [CIPP.CIPPTokenCache]::Store($TokenKeys[$Fetched.Index], ([CIPP.CippJson]::ToJson($Token, 20) ?? (ConvertTo-Json -InputObject $Token -Depth 20 -Compress)), $ExpiresOn)
                } catch {
                    Write-Information "Could not store the token fetched for $($TokenFetches[$Fetched.Index].Uri): $($_.Exception.Message)"
                }
            }
        }
    }

    foreach ($Item in $TenantRequests) {
        $Result = [pscustomobject]@{ TenantFilter = $Item.TenantFilter; Responses = [System.Collections.Generic.List[object]]::new(); Error = $null }
        $Results.Add($Result)
        $SubRequests = @($Item.Requests)
        if ($SubRequests.Count -eq 0) { continue }
        try {
            $Authorization = (Get-GraphToken -tenantid $Item.TenantFilter -scope $Scope -AsApp $AsApp).Authorization
        } catch {
            $Result.Error = $_.Exception.Message
            continue
        }
        for ($i = 0; $i -lt $SubRequests.Count; $i += 20) {
            $Body = @{ requests = @($SubRequests[$i..([Math]::Min($i + 19, $SubRequests.Count - 1))]) }
            $Request = [CIPP.CIPPConcurrentRequest]::new()
            $Request.Uri = $Url
            $Request.Method = 'POST'
            $Request.Body = [CIPP.CippJson]::ToJson($Body, 100) ?? (ConvertTo-Json -InputObject $Body -Compress -Depth 100)
            $Request.ContentType = 'application/json; charset=utf-8'
            $Headers = [System.Collections.Generic.Dictionary[string, string]]::new()
            $Headers['Authorization'] = $Authorization
            $Headers['User-Agent'] = $UserAgent
            if ($script:XMsThrottlePriority) { $Headers['x-ms-throttle-priority'] = $script:XMsThrottlePriority }
            $Request.Headers = $Headers
            $Requests.Add($Request)
            $Owners.Add($Result)
        }
    }

    if ($Requests.Count -gt 0) {
        foreach ($Sent in [CIPP.CIPPRestClient]::SendConcurrent($Requests, $MaxConcurrency, $MaxRetries, $StopToken)) {
            $Owner = $Owners[$Sent.Index]
            if ($Sent.Error) {
                $Owner.Error = $Sent.Error
                continue
            }
            if (-not $Sent.IsSuccess) {
                $Owner.Error = 'HTTP {0}: {1}' -f $Sent.StatusCode, $(if ($Sent.Result.HasContent) { $Sent.Result.Content })
                continue
            }
            try {
                foreach ($Response in ([CIPP.CippJson]::ConvertFromResponse($Sent.Result)).responses) { $Owner.Responses.Add($Response) }
            } catch {
                $Owner.Error = "Could not parse the batch response: $($_.Exception.Message)"
            }
        }
    }
    return $Results.ToArray()
}
