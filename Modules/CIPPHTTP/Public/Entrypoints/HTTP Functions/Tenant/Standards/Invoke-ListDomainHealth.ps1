function Invoke-ListDomainHealth {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.DomainAnalyser.Read
    .DESCRIPTION
        Performs real-time DNS health checks (MX, SPF, DMARC, DKIM, DNSSEC, MTA-STS, HTTPS) for a specific domain.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    Import-Module DNSHealth

    # The DNS check to run. Without it there is nothing to dispatch on, so reject rather
    # than fall through and return an empty body that reads like "no findings".
    if (-not $Request.Query.Action) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = [pscustomobject]@{'Results' = "The 'Action' parameter is required. Valid actions: GetDkimSelectors, ListDomainInfo, ReadAutoDiscover, ReadDkimRecord, ReadDmarcPolicy, ReadMXRecord, ReadNSRecord, ReadSpfRecord, ReadWhoisRecord, TestDNSSEC, TestHttpsCertificate, TestMtaSts." }
            })
    }

    # The domain every check resolves against.
    if (-not $Request.Query.Domain) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = [pscustomobject]@{'Results' = "The 'Domain' parameter is required." }
            })
    }

    try {
        $ConfigTable = Get-CippTable -tablename Config
        $Filter = "PartitionKey eq 'Domains' and RowKey eq 'Domains'"
        $Config = Get-CIPPAzDataTableEntity @ConfigTable -Filter $Filter

        $ValidResolvers = @('Google', 'CloudFlare')
        if ($ValidResolvers -contains $Config.Resolver) {
            $Resolver = $Config.Resolver
        } else {
            $Resolver = 'Google'
            $Config = @{
                PartitionKey = 'Domains'
                RowKey       = 'Domains'
                Resolver     = $Resolver
            }
            Add-CIPPAzDataTableEntity @ConfigTable -Entity $Config -Force
        }
    } catch {
        $Resolver = 'Google'
    }

    Set-DnsResolver -Resolver $Resolver
    Register-CIPPMailProviders

    $APIName = $Request.Params.CIPPEndpoint


    $StatusCode = [HttpStatusCode]::OK
    try {
        if ($Request.Query.Action) {
            if ($Request.Query.Domain -match '^(((?!-))(xn--|_{1,1})?[a-z0-9-]{0,61}[a-z0-9]{1,1}\.)*(xn--)?([a-z0-9][a-z0-9\-]{0,60}|[a-z0-9-]{1,30}\.[a-z]{2,})$') {
                $DomainTable = Get-CIPPTable -Table 'Domains'
                $Filter = "RowKey eq '{0}'" -f (ConvertTo-CIPPODataFilterValue -Value $Request.Query.Domain)
                $DomainInfo = Get-CIPPAzDataTableEntity @DomainTable -Filter $Filter

                # AnyTenant: the Domains row is per-tenant data; hide it from out-of-scope callers.
                # The DNS checks themselves are public data and stay open.
                $AllowedTenants = Test-CIPPAccess -Request $Request -TenantList
                $Restricted = $AllowedTenants -notcontains 'AllTenants'
                if ($Restricted) {
                    $DomainInfo = $DomainInfo | Select-CippAllowedTenantData -TenantProperty 'TenantGUID', 'TenantId'
                }

                switch ($Request.Query.Action) {
                    'ListDomainInfo' {
                        $Body = $DomainInfo
                    }
                    'GetDkimSelectors' {
                        $Body = ($DomainInfo.DkimSelectors | ConvertFrom-Json) -join ','
                    }
                    'ReadSpfRecord' {
                        $SpfQuery = @{
                            Domain = $Request.Query.Domain
                        }

                        if ($Request.Query.ExpectedInclude) {
                            $SpfQuery.ExpectedInclude = $Request.Query.ExpectedInclude
                        }

                        if ($Request.Query.Record) {
                            $SpfQuery.Record = $Request.Query.Record
                        }

                        $Body = Read-SpfRecord @SpfQuery
                    }
                    'ReadDmarcPolicy' {
                        $Body = Read-DmarcPolicy -Domain $Request.Query.Domain
                    }
                    'ReadDkimRecord' {
                        $DkimQuery = @{
                            Domain                       = $Request.Query.Domain
                            FallbackToMicrosoftSelectors = $true
                        }
                        if ($Request.Query.Selector) {
                            $DkimQuery.Selectors = ($Request.Query.Selector).trim() -split '\s*,\s*'

                            # Saving selectors writes the Domains row, so gate it on the permission the Domain
                            # Analyser write endpoints already require, not on role names: a role-name check
                            # skipped superadmin and custom roles that grant the permission (issue #898).
                            # Restricted callers may only persist selectors onto an in-scope row.
                            $AllowedPermissions = Get-CippRequestAllowedPermissions
                            $CanWriteSelectors = $AllowedPermissions -contains 'Tenant.DomainAnalyser.ReadWrite'
                            if ($CanWriteSelectors -and (-not $Restricted -or $DomainInfo)) {
                                $DkimSelectors = [string]($DkimQuery.Selectors | ConvertTo-Json -Compress)
                                if ($DomainInfo) {
                                    $DomainInfo.DkimSelectors = $DkimSelectors
                                } else {
                                    $DomainInfo = @{
                                        'RowKey'         = $Request.Query.Domain
                                        'PartitionKey'   = 'ManualEntry'
                                        'TenantId'       = 'NoTenant'
                                        'MailProviders'  = ''
                                        'TenantDetails'  = ''
                                        'DomainAnalyser' = ''
                                        'DkimSelectors'  = $DkimSelectors
                                    }
                                }
                                Write-Information $DomainInfo
                                Add-CIPPAzDataTableEntity @DomainTable -Entity $DomainInfo -Force
                            }
                        } elseif (![string]::IsNullOrEmpty($DomainInfo.DkimSelectors)) {
                            $DkimQuery.Selectors = [System.Collections.Generic.List[string]]($DomainInfo.DkimSelectors | ConvertFrom-Json)
                        }
                        $Body = Read-DkimRecord @DkimQuery

                    }
                    'ReadMXRecord' {
                        $Body = Read-MXRecord -Domain $Request.Query.Domain
                    }
                    'TestDNSSEC' {
                        $Body = Test-DNSSEC -Domain $Request.Query.Domain
                    }
                    'ReadWhoisRecord' {
                        $Body = Read-WhoisRecord -Query $Request.Query.Domain
                    }
                    'ReadNSRecord' {
                        $Body = Read-NSRecord -Domain $Request.Query.Domain
                    }
                    'TestHttpsCertificate' {
                        $HttpsQuery = @{
                            Domain = $Request.Query.Domain
                        }
                        if ($Request.Query.Subdomains) {
                            $HttpsQuery.Subdomains = ($Request.Query.Subdomains).trim() -split '\s*,\s*'
                        } else {
                            $HttpsQuery.Subdomains = 'www'
                        }

                        $Body = Test-HttpsCertificate @HttpsQuery
                        # Raw X509Chain / HttpResponseMessage hold native handles the response serialiser can't write
                        foreach ($Test in $Body.Tests) {
                            $Test.Chain = $null
                            $Test.HttpResponse = $null
                        }
                    }
                    'TestMtaSts' {
                        $HttpsQuery = @{
                            Domain = $Request.Query.Domain
                        }
                        $Body = Test-MtaSts @HttpsQuery
                    }
                    'ReadAutoDiscover' {
                        $AutoDiscoverQuery = @{
                            Domain = $Request.Query.Domain
                        }
                        if ($Request.Query.ExpectedTarget) {
                            $AutoDiscoverQuery.ExpectedTarget = $Request.Query.ExpectedTarget
                        }
                        $Body = Read-AutoDiscoverRecord @AutoDiscoverQuery
                    }
                    default {
                        $Body = [pscustomobject]@{'Results' = "Unknown Action '$($Request.Query.Action)'." }
                        $StatusCode = [HttpStatusCode]::BadRequest
                    }
                }
            } else {
                $body = [pscustomobject]@{'Results' = "Domain: $($Request.Query.Domain) is invalid" }
                $StatusCode = [HttpStatusCode]::BadRequest
            }
        }
    } catch {
        Write-LogMessage -API $APINAME -headers $Request.Headers -message "DNS Helper API failed. $($_.Exception.Message)" -Sev 'Error'
        $body = [pscustomobject]@{'Results' = "Failed. $($_.Exception.Message)" }
        $StatusCode = [HttpStatusCode]::InternalServerError
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $body
        })

}
