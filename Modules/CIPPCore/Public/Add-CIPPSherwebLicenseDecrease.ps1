function Add-CIPPSherwebLicenseDecrease {
    <#
    .SYNOPSIS
        Schedules a Sherweb decrease of one licence for each licence an offboarded user is losing.
    .DESCRIPTION
        Each licence is matched to a Sherweb subscription the same way the scheduled decrease checks it when it
        runs, then handed to Add-SherwebScheduledLicenseRemoval. Licences with no single Sherweb match, and
        subscriptions that decrease cannot be scheduled for, are skipped with a result line.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [Parameter(Mandatory = $true)]
        [string]$UserID,
        [string]$Username,
        # Licence SKU ids that stay assigned, so are not decreased.
        [string[]]$KeepLicenses = @(),
        $APIName = 'Offboard user',
        $Headers
    )

    try {
        $User = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$($UserID)?`$select=licenseAssignmentStates" -tenantid $TenantFilter
        $SkuIds = @(($User.licenseAssignmentStates | Where-Object { $_.state -eq 'Active' -and $_.skuId -notin $KeepLicenses }).skuId | Select-Object -Unique)
        if ($SkuIds.Count -eq 0) {
            return "No licences to remove for $Username, so no Sherweb decreases were scheduled."
        }
        $Subscriptions = @(Get-SherwebCurrentSubscription -TenantFilter $TenantFilter)
        $LicenseOverview = @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'LicenseOverview')
    } catch {
        if ($_.Exception.Message -eq 'No Sherweb mapping found') {
            return "Skipped Sherweb licence decreases for $($Username): this tenant is not mapped to a Sherweb customer."
        }
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Failed to schedule Sherweb licence decreases for $($Username): $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Error -LogData $ErrorMessage
        return $Message
    }

    $LicenseNames = @{}
    foreach ($Row in $LicenseOverview) { if ($Row.skuId -and $Row.License) { $LicenseNames[[string]$Row.skuId] = $Row.License } }
    $SubscriptionsBySku = @{}
    foreach ($Subscription in $Subscriptions) {
        $Matched = @(Get-SherwebLicenseMatch -ProductName $Subscription.productName -LicenseOverview $LicenseOverview)
        if ($Matched.Count -ne 1) { continue }
        $Key = [string]$Matched[0].skuId
        if (-not $SubscriptionsBySku[$Key]) { $SubscriptionsBySku[$Key] = [System.Collections.Generic.List[object]]::new() }
        $SubscriptionsBySku[$Key].Add($Subscription)
    }

    foreach ($SkuId in $SkuIds) {
        $Name = $LicenseNames[[string]$SkuId] ?? $SkuId
        $Candidates = $SubscriptionsBySku[[string]$SkuId]
        if (-not $Candidates) {
            "Skipped Sherweb decrease for $($Name): no Sherweb subscription matches this licence, so it was not bought through Sherweb or cannot be matched."
            continue
        }
        if ($Candidates.Count -gt 1) {
            "Skipped Sherweb decrease for $($Name): more than one Sherweb subscription matches this licence ($(@($Candidates.sku) -join ', ')). Schedule the decrease from CSP License Management."
            continue
        }
        try {
            $Result = Add-SherwebScheduledLicenseRemoval -TenantFilter $TenantFilter -SKU $Candidates[0].sku -Remove 1 -Headers $Headers
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Offboarding $($Username): $Result" -sev Info
            $Result
        } catch [System.ArgumentException] {
            $Message = "Skipped Sherweb decrease for $($Name): $($_.Exception.Message)"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Warning
            $Message
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            $Message = "Failed to schedule Sherweb decrease for $($Name): $($ErrorMessage.NormalizedError)"
            Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Error -LogData $ErrorMessage
            $Message
        }
    }
}
