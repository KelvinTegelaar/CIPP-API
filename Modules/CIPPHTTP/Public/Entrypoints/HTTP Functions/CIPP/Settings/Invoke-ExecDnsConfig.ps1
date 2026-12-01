function Invoke-ExecDnsConfig {
    <#
    .FUNCTIONALITY
        Entrypoint, AnyTenant
    .ROLE
        Tenant.Domains.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    # List of supported resolvers
    $ValidResolvers = @(
        'Google'
        'Cloudflare'
    )


    $StatusCode = [HttpStatusCode]::OK
    $Action = $Request.Query.Action ?? $Request.Body.Action
    $Domain = $Request.Query.Domain ?? $Request.Body.Domain
    $Resolver = $Request.Query.Resolver ?? $Request.Body.Resolver
    $Selector = $Request.Query.Selector ?? $Request.Body.Selector
    try {
        $ConfigTable = Get-CippTable -tablename Config
        $Filter = "PartitionKey eq 'Domains' and RowKey eq 'Domains'"
        $Config = Get-CIPPAzDataTableEntity @ConfigTable -Filter $Filter

        $DomainTable = Get-CippTable -tablename 'Domains'

        if ($ValidResolvers -notcontains $Config.Resolver) {
            $Config = @{
                PartitionKey = 'Domains'
                RowKey       = 'Domains'
                Resolver     = 'Google'
            }
            Add-CIPPAzDataTableEntity @ConfigTable -Entity $Config -Force
        }

        $updated = $false

        switch ($Action) {
            'SetConfig' {
                $Config = @{
                    PartitionKey     = 'Domains'
                    RowKey           = 'Domains'
                    Resolver         = $Config.Resolver
                    DomainExclusions = $Config.DomainExclusions ?? '[]'
                }
                if ($Resolver -and $ValidResolvers -contains $Resolver) {
                    $Config.Resolver = $Resolver
                    $updated = $true
                }
                # Wildcard patterns (*.voice.example.com) the Domain Analyser and DKIM baseline skip, comma or newline separated
                $ExclusionPatterns = $Request.Body.ExclusionPatterns
                if ($null -ne $ExclusionPatterns) {
                    $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
                    if ($AllowedTenants -notcontains 'AllTenants') {
                        return ([HttpResponseContext]@{
                                StatusCode = [HttpStatusCode]::Forbidden
                                Body       = [pscustomobject]@{'Results' = 'Domain exclusions apply to every tenant, so changing them needs access to all tenants.' }
                            })
                    }
                    $Patterns = @(@($ExclusionPatterns) -split '[,\s]+' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
                    $Invalid = $Patterns.Where({ $_ -notmatch '^[a-z0-9*.-]+$' -or $_ -notlike '*.*' -or ($_ -replace '[*.]').Length -lt 2 })
                    if ($Invalid.Count -gt 0) {
                        return ([HttpResponseContext]@{
                                StatusCode = [HttpStatusCode]::BadRequest
                                Body       = [pscustomobject]@{'Results' = "Error: not a valid domain pattern: $($Invalid -join ', '). Use a domain with optional wildcards, for example *.voice.example.com." }
                            })
                    }
                    $Config.DomainExclusions = [string](ConvertTo-Json -InputObject $Patterns -Compress)
                    $updated = $true
                }
                if ($updated) {
                    Add-CIPPAzDataTableEntity @ConfigTable -Entity $Config -Force
                    Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message 'DNS configuration updated' -Sev 'Info'
                    $body = [pscustomobject]@{'Results' = 'Success: DNS configuration updated.' }
                } else {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    $body = [pscustomobject]@{'Results' = 'Error: No DNS resolver or domain exclusions provided.' }
                }
            }
            'SetDkimConfig' {
                $Domain = $Domain
                $Selector = ($Selector).trim() -split '\s*,\s*'
                $DomainTable = Get-CIPPTable -Table 'Domains'
                $Filter = "RowKey eq '{0}'" -f (ConvertTo-CIPPODataFilterValue -Value $Domain)
                $DomainInfo = Get-CIPPAzDataTableEntity @DomainTable -Filter $Filter

                # AnyTenant: restricted callers may only edit domains whose every row is for a tenant in scope
                $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
                if ($AllowedTenants -notcontains 'AllTenants' -and (@($DomainInfo).Count -eq 0 -or @($DomainInfo | Select-CippAllowedTenantData -TenantProperty 'TenantGUID', 'TenantId').Count -lt @($DomainInfo).Count)) {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::Forbidden
                            Body       = [pscustomobject]@{'Results' = "$Domain belongs to a tenant your roles don't include." }
                        })
                }

                $DkimSelectors = [string]($Selector | ConvertTo-Json -Compress)
                if ($DomainInfo) {
                    $DomainInfo.DkimSelectors = $DkimSelectors
                } else {
                    $DomainInfo = @{
                        'RowKey'         = $Domain
                        'PartitionKey'   = 'ManualEntry'
                        'TenantId'       = 'NoTenant'
                        'MailProviders'  = ''
                        'TenantDetails'  = ''
                        'DomainAnalyser' = ''
                        'DkimSelectors'  = $DkimSelectors
                    }
                }
                Add-CIPPAzDataTableEntity @DomainTable -Entity $DomainInfo -Force
                Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "Updated DKIM selectors for domain: $Domain - Selectors: $($Selector -join ', ')" -Sev 'Info'
                $body = [pscustomobject]@{ 'Results' = "Success: DKIM selectors updated for $Domain. Selectors: $($Selector -join ', ')" }
            }
            'GetConfig' {
                $body = [pscustomobject]@{
                    Resolver          = $Config.Resolver
                    ExclusionPatterns = @(if ($Config.DomainExclusions) { ConvertFrom-Json -InputObject $Config.DomainExclusions })
                }
                Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message 'Retrieved DNS configuration' -Sev 'Debug'
            }
            { $_ -in 'AddMailProvider', 'RemoveMailProvider' } {
                $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
                if ($AllowedTenants -notcontains 'AllTenants') {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::Forbidden
                            Body       = [pscustomobject]@{'Results' = 'Mail providers apply to every tenant, so changing them needs access to all tenants.' }
                        })
                }
                # Existing provider row to update or remove; omitted on AddMailProvider to create a new one
                $ProviderRowKey = [string]$Request.Body.RowKey
                $ProviderRows = @(Get-CIPPAzDataTableEntity @ConfigTable -Filter "PartitionKey eq 'MailProviders'" -Property PartitionKey, RowKey, Name)
                $ExistingRow = if ($ProviderRowKey) { $ProviderRows.Where({ $_.RowKey -eq $ProviderRowKey }, 'First')[0] }
                if ($ProviderRowKey -and -not $ExistingRow) {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::NotFound
                            Body       = [pscustomobject]@{'Results' = 'That custom mail provider no longer exists. Refresh the list and try again.' }
                        })
                }

                if ($Action -eq 'RemoveMailProvider') {
                    if (-not $ProviderRowKey) {
                        return ([HttpResponseContext]@{
                                StatusCode = [HttpStatusCode]::BadRequest
                                Body       = [pscustomobject]@{'Results' = 'RowKey is required to remove a mail provider.' }
                            })
                    }
                    Remove-CIPPAzDataTableEntity -Force @ConfigTable -Entity $ExistingRow
                    Register-CIPPMailProviders -Force
                    Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "Removed custom mail provider $($ExistingRow.Name)" -Sev 'Info'
                    $body = [pscustomobject]@{ 'Results' = "Removed mail provider $($ExistingRow.Name)." }
                    break
                }

                # Display name shown as the detected mail provider
                $ProviderName = ([string]$Request.Body.Name).Trim()
                # Regular expression matched against each MX host name
                $MxMatch = ([string]$Request.Body.MxMatch).Trim()
                # Regular expression matched against SPF include domains when the include varies per customer
                $SpfMatch = ([string]$Request.Body.SpfMatch).Trim()
                $SpfReplace = @(@($Request.Body.SpfReplace) -split '[,\s]+' | Where-Object { $_ })
                $Selectors = @(@($Request.Body.Selectors) -split '[,\s]+' | Where-Object { $_ })
                $MinimumSelectorPass = if ([string]::IsNullOrWhiteSpace([string]$Request.Body.MinimumSelectorPass)) { 1 } else { $Request.Body.MinimumSelectorPass -as [int] }

                $Problem = $null
                $MxRegex = $null
                if (-not $ProviderName -or -not $MxMatch) {
                    $Problem = 'A name and an MX pattern are required.'
                } elseif ($null -eq $MinimumSelectorPass -or $MinimumSelectorPass -lt 0) {
                    $Problem = 'The minimum number of DKIM selectors must be a whole number of 0 or more.'
                } elseif ($ProviderRows.Where({ $_.Name -eq $ProviderName -and $_.RowKey -ne $ProviderRowKey }).Count -gt 0) {
                    $Problem = "A custom mail provider named '$ProviderName' already exists."
                } else {
                    try { $MxRegex = [regex]::new($MxMatch) } catch { $Problem = "The MX pattern is not a valid regular expression: $($_.Exception.InnerException.Message)" }
                    if (-not $Problem -and $SpfMatch) {
                        try { [void][regex]::new($SpfMatch) } catch { $Problem = "The SPF match pattern is not a valid regular expression: $($_.Exception.InnerException.Message)" }
                    }
                    if (-not $Problem) {
                        $GroupNames = @($MxRegex.GetGroupNames())
                        $Unknown = $SpfReplace.Where({ $_ -ne 'DomainNameDashNotation' -and $GroupNames -notcontains $_ })
                        if ($Unknown.Count -gt 0) {
                            $Problem = "SPF replace names must be named groups in the MX pattern, such as (?<Prefix>...), or DomainNameDashNotation. Not found: $($Unknown -join ', ')"
                        }
                    }
                }
                if ($Problem) {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::BadRequest
                            Body       = [pscustomobject]@{'Results' = "Error: $Problem" }
                        })
                }

                $ProviderEntity = @{
                    PartitionKey        = 'MailProviders'
                    RowKey              = if ($ProviderRowKey) { $ProviderRowKey } else { [guid]::NewGuid().ToString() }
                    Name                = $ProviderName
                    MxMatch             = $MxMatch
                    SpfInclude          = ([string]$Request.Body.SpfInclude).Trim()
                    SpfMatch            = $SpfMatch
                    SpfReplace          = [string][CIPP.CippJson]::ToJson($SpfReplace, 2)
                    Selectors           = [string][CIPP.CippJson]::ToJson($Selectors, 2)
                    MinimumSelectorPass = [int]$MinimumSelectorPass
                    MxComment           = ([string]$Request.Body.MxComment).Trim()
                    SpfComment          = ([string]$Request.Body.SpfComment).Trim()
                    DkimComment         = ([string]$Request.Body.DkimComment).Trim()
                }
                Add-CIPPAzDataTableEntity @ConfigTable -Entity $ProviderEntity -Force
                Register-CIPPMailProviders -Force
                Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "Saved custom mail provider $ProviderName" -Sev 'Info'
                $body = [pscustomobject]@{ 'Results' = "Saved mail provider $ProviderName. Domain Analyser results pick it up at the next run." }
            }
            'TestMailProvider' {
                # MX host name to identify, for example contoso-com.mail.protection.outlook.com
                $Hostname = ([string]$Request.Body.Hostname).Trim()
                if (-not $Hostname) {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::BadRequest
                            Body       = [pscustomobject]@{'Results' = 'Enter an MX host name to test.' }
                        })
                }
                # DNS answers end in a dot, so patterns written against them expect one
                if (-not $Hostname.EndsWith('.')) { $Hostname = "$Hostname." }
                Register-CIPPMailProviders
                $Matched = $null
                $ExpectedInclude = ''
                foreach ($Provider in @(Get-MailProvider)) {
                    try {
                        if ($Hostname -notmatch $Provider.MxMatch) { continue }
                    } catch { continue }
                    $ReplaceList = [System.Collections.Generic.List[string]]::new()
                    foreach ($Var in @($Provider.SpfReplace)) {
                        if (-not $Var) { continue }
                        $ReplaceList.Add($(if ($Var -eq 'DomainNameDashNotation') { '<your-domain-with-dashes>' } else { $Matches.$Var }))
                    }
                    $ExpectedInclude = $Provider.SpfInclude -f ($ReplaceList -join ', ')
                    $Matched = $Provider
                    break
                }
                $Hostname = $Hostname.TrimEnd('.')
                $Result = if ($Matched) {
                    $Kind = if ($Matched.Source -eq 'Custom') { 'custom' } else { 'built-in' }
                    $IncludeText = if ($ExpectedInclude) { " Expected SPF include: $ExpectedInclude." } else { ' No SPF include is expected.' }
                    "$Hostname is detected as $($Matched.Name) ($Kind provider).$IncludeText"
                } else {
                    "$Hostname does not match any mail provider, so its domains show as Unknown."
                }
                $body = [pscustomobject]@{ Results = $Result }
            }
            'RemoveDomain' {
                $Filter = "RowKey eq '{0}'" -f (ConvertTo-CIPPODataFilterValue -Value $Domain)
                $DomainRow = Get-CIPPAzDataTableEntity @DomainTable -Filter $Filter -Property PartitionKey, RowKey, TenantGUID, TenantId

                # AnyTenant: restricted callers may only remove domains whose every row is for a tenant in scope
                $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
                if ($AllowedTenants -notcontains 'AllTenants' -and (@($DomainRow).Count -eq 0 -or @($DomainRow | Select-CippAllowedTenantData -TenantProperty 'TenantGUID', 'TenantId').Count -lt @($DomainRow).Count)) {
                    return ([HttpResponseContext]@{
                            StatusCode = [HttpStatusCode]::Forbidden
                            Body       = [pscustomobject]@{'Results' = "$Domain belongs to a tenant your roles don't include." }
                        })
                }

                Remove-CIPPAzDataTableEntity -Force @DomainTable -Entity $DomainRow
                Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "Removed Domain - $Domain " -Sev 'Info'
                $body = [pscustomobject]@{ 'Results' = "Domain removed - $Domain" }
            }
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API $APIName -tenant 'Global' -headers $Headers -message "DNS Config API failed. $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
        $body = [pscustomobject]@{'Results' = "Failed. $($ErrorMessage.NormalizedError)" }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $body
        })

}
