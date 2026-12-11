function Get-CIPPBaselineOutBoundSpamAlertState {
    <#
    .SYNOPSIS
        Prepare hook for OutBoundSpamAlert: the Default outbound spam policy's alert and BCC settings.
    .DESCRIPTION
        The BCC recipient is graded only when the baseline turns the copies on, and as
        membership: it must be among the tenant's recipients, and addresses added outside the
        baseline are left alone. A value of several addresses is not graded. Current carries the
        BCC edit the write sends: an add of a graded recipient the tenant lacks, the saved text
        as before when the recipient is not graded, and nothing otherwise.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        $TenantFilter
    )

    $Policy = @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'ExoHostedOutboundSpamFilterPolicy').Where({ $_.Name -eq 'Default' }, 'First')[0]
    if (-not $Policy) { return @{ Current = $null } }

    $Variables = $Item.Variables
    $Expected = [ordered]@{ NotifyOutboundSpam = $Variables.NotifyOutboundSpam; NotifyOutboundSpamRecipients = @($Variables.OutboundSpamContact) }
    $Current = [ordered]@{ NotifyOutboundSpam = $Policy.NotifyOutboundSpam; NotifyOutboundSpamRecipients = $Policy.NotifyOutboundSpamRecipients }
    if ("$($Variables.BccSuspiciousOutboundMail)" -ne '') {
        $Expected.BccSuspiciousOutboundMail = $Variables.BccSuspiciousOutboundMail
        $Current.BccSuspiciousOutboundMail = $Policy.BccSuspiciousOutboundMail
    }
    $Contact = $Variables.BccSuspiciousOutboundContact
    $Recipient = "$Contact".Trim()
    $BccEdit = @{ '@odata.type' = '#Exchange.GenericHashTable'; Add = @() }
    if ($Variables.BccSuspiciousOutboundMail -eq $true -and $Contact -is [string] -and $Recipient -and $Recipient -notmatch '[,;]') {
        $Expected.BccSuspiciousOutboundAdditionalRecipients = $Recipient
        $Present = @($Policy.BccSuspiciousOutboundAdditionalRecipients) -contains $Recipient
        $Current.BccSuspiciousOutboundAdditionalRecipients = if ($Present) { $Recipient } else { $Policy.BccSuspiciousOutboundAdditionalRecipients }
        if (-not $Present) { $BccEdit.Add = @($Recipient) }
    } elseif ("$Contact" -ne '') {
        $BccEdit = $Contact
    }
    $Current.BccRecipientsEdit = $BccEdit

    @{
        Expected = [PSCustomObject]$Expected
        Current  = [PSCustomObject]$Current
    }
}
