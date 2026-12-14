function Get-CIPPBaselineEnableLitigationHoldState {
    <#
    .SYNOPSIS
        Prepare hook for EnableLitigationHold: licensed mailboxes with missing, short or unreadable holds.
    .DESCRIPTION
        Licensing is the whole difficulty here - litigation hold needs an archiving or
        enterprise plan, and enabling it without one fails per mailbox. Set-CIPPDBCacheMailboxes
        precomputes LicensedForLitigationHold from the same PersistedCapabilities the classic
        standard tested by hand, so the predicate is a single flag rather than five -contains.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($Item, $TenantFilter)

    $Mailboxes = @(@(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'Mailboxes' -Fields 'UPN', 'LicensedForLitigationHold', 'LitigationHoldEnabled', 'LitigationHoldDuration').Where({ $_ }))
    if ($Mailboxes.Count -eq 0) { return @{ Current = $null } }

    $Days = 0
    $Unlimited = "$($Item.Variables.days)" -eq 'Unlimited'
    $Culture = [cultureinfo]::InvariantCulture
    $GradeDuration = $Unlimited -or ([int]::TryParse("$($Item.Variables.days)", [Globalization.NumberStyles]::Integer, $Culture, [ref]$Days) -and $Days -gt 0)
    $Held = [timespan]::Zero
    $Offending = @($Mailboxes.Where({
            $_.LicensedForLitigationHold -eq $true -and ($_.LitigationHoldEnabled -ne $true -or
                ($GradeDuration -and "$($_.LitigationHoldDuration)" -ne 'Unlimited' -and
                (-not [timespan]::TryParse("$($_.LitigationHoldDuration)", $Culture, [ref]$Held) -or $Unlimited -or $Held.TotalDays -lt $Days)))
        }))

    @{
        Current = [PSCustomObject]@{
            offenders = @($Offending.UPN | Sort-Object)
            targets   = @($Offending | ForEach-Object { [PSCustomObject]@{ id = "$($_.UPN)" } })
        }
    }
}
