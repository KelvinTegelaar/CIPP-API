function Invoke-ListIntegratedApps {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.IntegratedApps.Read
    .SYNOPSIS
        List Integrated apps (Microsoft 365 admin center)
    .DESCRIPTION
        Lists a tenant's Integrated apps from the Microsoft 365 admin center: deployed apps, blocked store apps, or one
        searchable page of the store catalog (Teams, Outlook and Microsoft 365 apps).
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Query.tenantFilter
    if ([string]::IsNullOrWhiteSpace($TenantFilter) -or $TenantFilter -eq 'AllTenants') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Select a single tenant to list or search its integrated apps.' } })
    }
    # deployed (default), available (one page of the store catalog) or blocked
    $Type = switch ("$($Request.Query.type)") {
        'available' { 'available' }
        'blocked' { 'blocked' }
        default { 'deployed' }
    }

    try {
        # Text to search the store catalog for (type=available)
        $Query = "$($Request.Query.query)".Trim()
        $Result = Get-CIPPIntegratedApps -TenantFilter $TenantFilter -Type $Type -Query $Query -NextLink $Request.Query.nextLink
        # Assigned outside an if-expression: one row or none would otherwise unwrap to an object or $null.
        $Body = @($Result.Apps)
        # Custom Outlook add-ins installed through Exchange (from .xml templates) are listed with the deployed apps as exo:<AppId>.
        if ($Type -eq 'deployed') {
            $AddIns = try { @(New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-App' -cmdParams @{ OrganizationApp = $true }) } catch {
                Write-LogMessage -headers $Request.Headers -API $Request.Params.CIPPEndpoint -tenant $TenantFilter -message "Could not read Outlook add-ins from Exchange: $($_.Exception.Message)" -Sev 'Warning'
                @()
            }
            $Exo = foreach ($AddIn in $AddIns) {
                if ("$($AddIn.Type)" -ne 'Private') { continue }
                [PSCustomObject]@{
                    id                     = "exo:$($AddIn.AppId)"
                    titleId                = "exo:$($AddIn.AppId)"
                    title                  = $AddIn.DisplayName
                    appType                = 'OutlookAddIn'
                    hostProducts           = 'Outlook'
                    currentVersion         = "$($AddIn.AppVersion)"
                    manifestId             = "$($AddIn.AppId)"
                    deploymentStatus       = if ($AddIn.Enabled) { 'OK' } else { 'Disabled' }
                    isDeployed             = [bool]$AddIn.Enabled
                    userAssignmentCategory = "$($AddIn.ProvidedTo)"
                    developerName          = $AddIn.ProviderName
                }
            }
            $Body = @($Body + @($Exo))
        }
        # Also list matching custom app packages from Integrated App Templates first, as custom:<GUID> (type=available, first page)
        if ($Type -eq 'available' -and $Request.Query.includeCustom -eq $true -and -not $Request.Query.nextLink) {
            $Table = Get-CippTable -tablename 'templates'
            $Custom = foreach ($Row in (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'IntegratedAppTemplate'")) {
                $Template = try { $Row.JSON | ConvertFrom-Json -Depth 10 -ErrorAction Stop } catch { $null }
                if ("$($Template.appKind)" -ne 'Custom' -or ($Query -and "$($Template.displayName) $($Template.custom.title)".IndexOf($Query, [StringComparison]::OrdinalIgnoreCase) -lt 0)) { continue }
                [PSCustomObject]@{
                    id             = "custom:$($Row.RowKey)"
                    titleId        = "custom:$($Row.RowKey)"
                    title          = "$($Template.displayName) (custom app $($Template.custom.version))"
                    appType        = 'LOB'
                    currentVersion = $Template.custom.version
                    manifestId     = $Template.custom.manifestId
                }
            }
            $Body = @(@($Custom) + $Body)
        }
        if ($Type -eq 'available') { $Body = @{ Results = $Body; Metadata = @{ nextLink = $Result.NextLink } } }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Body = @{ Results = "Failed to list integrated apps: $($ErrorMessage.NormalizedError)" }
        Write-LogMessage -headers $Request.Headers -API $Request.Params.CIPPEndpoint -tenant $TenantFilter -message $Body.Results -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
