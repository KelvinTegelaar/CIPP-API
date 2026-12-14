function Get-CIPPOutlookAddInUserList {
    <#
    .SYNOPSIS
        Expands groups to the people an Exchange Outlook add-in can be limited to.
    .DESCRIPTION
        Set-App -UserList takes user and linked mailboxes only, never groups, so each group's direct members are kept
        when they have one of those mailboxes. Picked users are passed through for Exchange to check. Reads nothing
        itself: callers pass the tenant's cached Groups (id, displayName, members) and Mailboxes
        (ExternalDirectoryObjectId, recipientTypeDetails) rows. Returns lower-case object ids, sorted.
    .PARAMETER Group
        Group display names or object ids.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [string[]]$Group = @(),
        [string[]]$UserId = @(),
        $Groups,
        $Mailboxes
    )

    $Ids = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach ($Id in $UserId) { if ($Id) { [void]$Ids.Add($Id.ToLowerInvariant()) } }

    if ($Group.Count -gt 0) {
        $MailboxUsers = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($Mailbox in $Mailboxes) {
            if ($Mailbox.ExternalDirectoryObjectId -and "$($Mailbox.recipientTypeDetails)" -in 'UserMailbox', 'LinkedMailbox') { [void]$MailboxUsers.Add("$($Mailbox.ExternalDirectoryObjectId)") }
        }
        foreach ($Ref in $Group) {
            $Match = $null
            # Names compare with -eq: display names can carry characters a hashtable key would not ignore.
            foreach ($Row in $Groups) { if ("$($Row.id)" -eq $Ref -or "$($Row.displayName)" -eq $Ref) { $Match = $Row; break } }
            if (-not $Match) { throw [System.Management.Automation.ItemNotFoundException]::new("Group '$Ref' was not found in CIPP's list of groups for this tenant. If it was created recently, refresh the groups cache and try again.") }
            $Added = 0
            foreach ($Member in @($Match.members)) {
                if ($Member.id -and $MailboxUsers.Contains("$($Member.id)")) { [void]$Ids.Add("$($Member.id)".ToLowerInvariant()); $Added++ }
            }
            if ($Added -eq 0) { throw [System.ArgumentException]::new("No member of '$($Match.displayName)' has their own mailbox, so the Outlook add-in cannot go to that group. Members of nested groups and shared mailboxes are not included.") }
        }
    }
    if ($Ids.Count -gt 1000) { throw [System.ArgumentException]::new("An Outlook add-in can be limited to at most 1,000 people; this selection has $($Ids.Count). Deploy it to everyone instead.") }
    [string[]]@($Ids)
}
