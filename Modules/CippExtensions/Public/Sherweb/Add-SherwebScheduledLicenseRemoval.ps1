function Add-SherwebScheduledLicenseRemoval {
    <#
    .SYNOPSIS
        Schedules a Sherweb subscription decrease to run just after the subscription's next renewal.
    .DESCRIPTION
        Committed (NCE) subscriptions can only be decreased in the first seven days of a new term, so the task
        (Invoke-SherwebScheduledLicenseRemoval) runs 1-6 days after the renewal date, never before it. Throws an
        ArgumentException when the decrease cannot be scheduled (no renewal date, or the run date has passed).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [Parameter(Mandatory = $true)]
        [string]$SKU,
        [int]$Remove = 1,
        [int]$DaysAfterRenewal = 1,
        $Headers
    )

    if ($Remove -lt 1) { $Remove = 1 }
    if ($DaysAfterRenewal -lt 1) { $DaysAfterRenewal = 1 }
    if ($DaysAfterRenewal -gt 6) { $DaysAfterRenewal = 6 }

    $Subscription = Get-SherwebCurrentSubscription -TenantFilter $TenantFilter -SKU $SKU | Select-Object -First 1
    if (-not $Subscription) {
        throw [System.Management.Automation.ItemNotFoundException]::new("No existing subscription with SKU '$SKU' found.")
    }
    $RenewalDate = $Subscription.commitmentTerm.renewalConfiguration.renewalDate
    if (-not $RenewalDate) {
        throw [System.ArgumentException]::new("The subscription '$($Subscription.productName)' does not have a renewal date, so a decrease cannot be scheduled at renewal.")
    }
    # The renewal date is a calendar date (the first day of the next term); treat it as UTC midnight.
    $RenewalDay = [datetime]::SpecifyKind(([datetime]$RenewalDate).Date, [System.DateTimeKind]::Utc)
    $RunAt = $RenewalDay.AddDays($DaysAfterRenewal)
    if ($RunAt -le [datetime]::UtcNow) {
        throw [System.ArgumentException]::new("The renewal date ($($RenewalDay.ToString('yyyy-MM-dd'))) plus $DaysAfterRenewal day(s) is already in the past. If the subscription renewed less than seven days ago, use the immediate decrease action instead.")
    }

    $TaskBody = [pscustomobject]@{
        TenantFilter  = $TenantFilter
        Name          = "Decrease Sherweb License at Renewal: $($Subscription.productName) (-$Remove)"
        Command       = @{
            value = 'Invoke-SherwebScheduledLicenseRemoval'
            label = 'Invoke-SherwebScheduledLicenseRemoval'
        }
        Parameters    = [pscustomobject]@{
            SKU    = $SKU
            Remove = $Remove
        }
        ScheduledTime = [int64]([datetimeoffset]$RunAt).ToUnixTimeSeconds()
    }
    $null = Add-CIPPScheduledTask -Task $TaskBody -hidden $false -Headers $Headers
    return "Scheduled a decrease of $Remove license(s) for '$($Subscription.productName)' on $($RunAt.ToString('yyyy-MM-dd HH:mm')) UTC, $DaysAfterRenewal day(s) after the renewal date of $($RenewalDay.ToString('yyyy-MM-dd')). Committed subscriptions can only be decreased in the first seven days of a new term, so the task runs just after renewal rather than before it. The decrease only executes if at least $Remove license(s) are unassigned at that time."
}
