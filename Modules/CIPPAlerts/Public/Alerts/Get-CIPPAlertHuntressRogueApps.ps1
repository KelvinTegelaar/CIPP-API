function Get-CIPPAlertHuntressRogueApps {
    <#
    .SYNOPSIS
        Check for rogue apps in a Tenant
    .DESCRIPTION
        This function checks for rogue apps in the tenant by comparing the service principals in the tenant with the CIPP curated list of known rogue apps (Config/MaliciousApps.json).
    .FUNCTIONALITY
        Entrypoint
    .LINK
        https://docs.cipp.app/user-documentation/tenant/administration/alert-configuration/rogue-apps
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $false)]
        [Alias('input')]
        $InputValue,
        $TenantFilter
    )

    try {
        $CippApps = @((Get-Content -Path (Join-Path $env:CIPPRootPath 'Config\MaliciousApps.json') -ErrorAction Stop | ConvertFrom-Json).applications)
        $AppDetails = @{}
        foreach ($App in $CippApps) {
            if ($App.appId) { $AppDetails[([string]$App.appId).ToLowerInvariant()] = $App }
        }
        $RogueAppIds = @($AppDetails.Keys)
        if ($RogueAppIds.Count -eq 0) { throw 'The CIPP rogue app list (MaliciousApps.json) is empty' }

        $Requests = @(for ($i = 0; $i -lt $RogueAppIds.Count; $i += 15) {
                $Chunk = $RogueAppIds[$i..([Math]::Min($i + 14, $RogueAppIds.Count - 1))]
                @{
                    id     = [string]$i
                    method = 'GET'
                    url    = "servicePrincipals?`$select=id,appId,appDisplayName,accountEnabled,createdDateTime&`$filter=appId in ('$($Chunk -join "','")')"
                }
            })
        $Responses = New-GraphBulkRequest -Requests $Requests -tenantid $TenantFilter

        $AlertData = foreach ($Response in $Responses) {
            if (($Response.status -as [int]) -ge 400) { throw "Graph returned $($Response.status) looking up service principals: $($Response.body.error.message)" }
            foreach ($ServicePrincipal in $Response.body.value) {
                # If IgnoreDisabledApps is true, skip disabled service principals
                if ($InputValue -eq $true -and $ServicePrincipal.accountEnabled -ne $true) { continue }
                $RogueApp = $AppDetails[([string]$ServicePrincipal.appId).ToLowerInvariant()]
                [pscustomobject]@{
                    'Id'          = $ServicePrincipal.id
                    'App Name'    = $RogueApp.name ?? $ServicePrincipal.appDisplayName
                    'App Id'      = $ServicePrincipal.appId
                    'Description' = $RogueApp.description
                    'Enabled'     = $ServicePrincipal.accountEnabled
                    'Created'     = $ServicePrincipal.createdDateTime
                    'Tags'        = $RogueApp.tags -join ', '
                    'References'  = $RogueApp.references -join ', '
                }
            }
        }
        Write-AlertTrace -cmdletName $MyInvocation.MyCommand -tenantFilter $TenantFilter -data $AlertData
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'Alerts' -tenant $TenantFilter -message "Failed to check for rogue apps for $($TenantFilter): $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
    }
}
