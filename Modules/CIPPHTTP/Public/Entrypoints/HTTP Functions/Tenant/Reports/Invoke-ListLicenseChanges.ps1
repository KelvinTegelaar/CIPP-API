function Invoke-ListLicenseChanges {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Tenant.Directory.Read
    .SYNOPSIS
        List licences added to and removed from users in the last 30 days
    .DESCRIPTION
        Lists one row per licence added to or removed from a user in the last 30 days, with who made the change (a user or an app such as group-based licensing), read from the Entra directory audit log. The audit log needs Entra ID P1. Supports UseReportDB=true to serve cached data from the reporting database; AllTenants always uses the cache.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    # The tenant to list licence changes for, or AllTenants for every tenant (served from the cache)
    $TenantFilter = $Request.Query.tenantFilter
    # Serve from the reporting database cache instead of the live audit log. AllTenants always uses the cache.
    $UseReportDB = [System.Convert]::ToBoolean($Request.Query.UseReportDB ?? $false)
    # Return one row per licence with how many times it was added and removed and the users involved, instead of one row per change
    $Totals = [System.Convert]::ToBoolean($Request.Query.Totals ?? $false)

    try {
        if ($TenantFilter -eq 'AllTenants') {
            $ByTenant = Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'LicenseChanges' -ByTenant
            $Body = @(foreach ($Tenant in $ByTenant.Keys) {
                    foreach ($Row in $ByTenant[$Tenant]) {
                        $Parsed = try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                        $Parsed.PSObject.Properties.Add([psnoteproperty]::new('Tenant', $Tenant))
                        $Parsed.PSObject.Properties.Add([psnoteproperty]::new('CacheTimestamp', $Row.Timestamp))
                        $Parsed
                    }
                })
        } elseif ($UseReportDB) {
            $Rows = @(Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'LicenseChanges')
            if ($Rows.Count -eq 0) {
                throw [System.Management.Automation.ItemNotFoundException]::new("No cached licence changes for $TenantFilter. Sync the report data first.")
            }
            $Body = @(foreach ($Row in $Rows) {
                    if ($Row.RowKey -eq 'LicenseChanges-Count') { continue }
                    $Parsed = try { [CIPP.CippJson]::ConvertFromJson($Row.Data, $null) } catch { continue }
                    $Parsed.PSObject.Properties.Add([psnoteproperty]::new('CacheTimestamp', $Row.Timestamp))
                    $Parsed
                })
        } else {
            $Start = [datetime]::UtcNow.AddDays(-30).ToString('s') + 'Z'
            $Uri = "https://graph.microsoft.com/v1.0/auditLogs/directoryAudits?`$filter=activityDisplayName eq 'Change user license' and activityDateTime ge $Start&`$select=id,activityDateTime,activityDisplayName,result,initiatedBy,targetResources,additionalDetails&`$top=999"
            $Body = @(New-GraphGetRequest -uri $Uri -tenantid $TenantFilter -AsApp $true -Stream | ConvertFrom-CIPPLicenseAuditEvent -TenantFilter $TenantFilter)
        }
        if ($Totals) {
            $ByLicense = @{}
            foreach ($Row in $Body) {
                $Key = "$($Row.Tenant)|$($Row.skuId)"
                $Total = $ByLicense[$Key]
                if (-not $Total) {
                    $Total = @{
                        Row     = $Row
                        Added   = 0
                        Removed = 0
                        # A user who gets the same licence twice is counted twice and named once, whatever their UPN was at the time
                        Users   = @{ Added = @{}; Removed = @{} }
                    }
                    $ByLicense[$Key] = $Total
                }
                if ($Row.change -ne 'Added' -and $Row.change -ne 'Removed') { continue }
                $Total[$Row.change]++
                $UserKey = [string]($Row.userId ? $Row.userId : $Row.userPrincipalName)
                $Names = $Total.Users[$Row.change]
                if ($UserKey -and (-not $Names[$UserKey] -or ($Row.userPrincipalName -and $Names[$UserKey] -eq $Row.userId))) {
                    $Names[$UserKey] = [string]($Row.userPrincipalName ? $Row.userPrincipalName : $Row.userId)
                }
            }
            $Rows = @(foreach ($Total in $ByLicense.Values) {
                    $Row = $Total.Row
                    $Out = [ordered]@{}
                    if ($Row.Tenant) { $Out.Tenant = $Row.Tenant }
                    $Out.license = $Row.license
                    $Out.skuPartNumber = $Row.skuPartNumber
                    $Out.skuId = $Row.skuId
                    $Out.added = $Total.Added
                    $Out.removed = $Total.Removed
                    $Out.netChange = $Total.Added - $Total.Removed
                    $Out.addedUsers = @($Total.Users.Added.Values | Sort-Object)
                    $Out.removedUsers = @($Total.Users.Removed.Values | Sort-Object)
                    if ($Row.CacheTimestamp) { $Out.CacheTimestamp = $Row.CacheTimestamp }
                    [PSCustomObject]$Out
                })
            $Body = @($Rows | Sort-Object -Property Tenant, license)
        } else {
            $Body = @($Body | Sort-Object -Property activityDateTime -Descending)
            # Only the newest change of a licence on a user can be undone: an older one has been superseded
            $Seen = [System.Collections.Generic.HashSet[string]]::new()
            foreach ($Row in $Body) { $Row.PSObject.Properties.Add([psnoteproperty]::new('latestChange', $Seen.Add("$($Row.Tenant)|$($Row.userId)|$($Row.skuId)"))) }
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Failed to list licence changes: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Error = $ErrorMessage.NormalizedError }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
