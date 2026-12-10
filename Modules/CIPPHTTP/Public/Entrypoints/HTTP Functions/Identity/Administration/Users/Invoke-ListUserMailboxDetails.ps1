function Invoke-ListUserMailboxDetails {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Exchange.Mailbox.Read
    .DESCRIPTION
        Retrieves detailed Exchange Online mailbox properties for a specific user, including quotas, archive status, and protocols.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    # Interact with query parameters or the body of the request.
    $TenantFilter = $Request.Query.tenantFilter
    $UserID = $Request.Query.UserID
    $UserMail = $Request.Query.userMail
    if (-not $UserID) {
        # Without a user every cmdlet below runs against every mailbox in the tenant
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'UserID is required' } })
    }

    # Archive size and item count are the slow part of the mailbox detail (Get-MailboxStatistics
    # -Archive). Set-CIPPDBCacheMailboxes already caches both per mailbox, keyed by the Entra object
    # id, so when the reporting DB has a row for this user we read them from there and drop that
    # cmdlet from the bulk request; only fall back to the live call when there is no cached row.
    $CachedMailbox = $null
    try {
        $ReportingTable = Get-CIPPTable -TableName 'CippReportingDB'
        $CachedEntity = Get-CIPPAzDataTableEntity @ReportingTable -Filter "PartitionKey eq '$(ConvertTo-CIPPODataFilterValue -Value $TenantFilter)' and RowKey eq 'Mailboxes-$(ConvertTo-CIPPODataFilterValue -Value $UserID)'"
        if ($CachedEntity.Data) {
            $CachedMailbox = $CachedEntity.Data | ConvertFrom-Json
        }
    } catch {
        $CachedMailbox = $null
    }
    $UseCachedArchiveStats = $null -ne $CachedMailbox

    try {
        $Requests = @(
            @{
                CmdletInput = @{
                    CmdletName = 'Get-Mailbox'
                    Parameters = @{ Identity = $UserID }
                }
            }
            @{
                CmdletInput = @{
                    CmdletName = 'Get-MailboxPermission'
                    Parameters = @{ Identity = $UserID }
                }
            }
            @{
                CmdletInput = @{
                    CmdletName = 'Get-CASMailbox'
                    Parameters = @{ Identity = $UserID }
                }
            }
            @{
                CmdletInput = @{
                    CmdletName = 'Get-OrganizationConfig'
                }
            }
            # Only fetch archive statistics live when the reporting DB has no cached copy.
            if (-not $UseCachedArchiveStats) {
                @{
                    CmdletInput = @{
                        CmdletName = 'Get-MailboxStatistics'
                        Parameters = @{ Identity = $UserID; Archive = $true }
                    }
                }
            }
            @{
                CmdletInput = @{
                    CmdletName = 'Get-BlockedSenderAddress'
                    Parameters = @{ SenderAddress = $UserMail }
                }
            }
            @{
                CmdletInput = @{
                    CmdletName = 'Get-RecipientPermission'
                    Parameters = @{ Identity = $UserID }
                }
            }
            @{
                CmdletInput = @{
                    CmdletName = 'Get-FocusedInbox'
                    Parameters = @{ Identity = $UserID }
                }
            }
            @{
                CmdletInput = @{
                    CmdletName = 'Get-MailboxMessageConfiguration'
                    Parameters = @{ Identity = $UserID }
                }
            }
        )
        # Exchange runs a $batch's cmdlets one after another; one per batch, in parallel, takes ~2 s instead of ~8 s
        $Results = New-ExoBulkRequest -TenantId $TenantFilter -CmdletArray $Requests -returnWithCommand $true -BatchSize 1 -MaxConcurrency $Requests.Count

        # Assign variables from $Results
        $MailboxDetailedRequest = $Results.'Get-Mailbox'
        $PermsRequest = $Results.'Get-MailboxPermission'
        $CASRequest = $Results.'Get-CASMailbox'
        $OrgConfig = $Results.'Get-OrganizationConfig'
        $ArchiveSizeRequest = $Results.'Get-MailboxStatistics'
        $BlockedSender = $Results.'Get-BlockedSenderAddress'
        $PermsRequest2 = $Results.'Get-RecipientPermission'
        $FocusedInboxRequest = $Results.'Get-FocusedInbox'
        $MessageConfigRequest = $Results.'Get-MailboxMessageConfiguration'

        # Mailbox settings of another user are only reachable app-only; the page still loads without them
        try {
            $MailboxSettings = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/users/$UserID/mailboxSettings" -tenantid $TenantFilter -AsApp $true
        } catch {
            $MailboxSettings = $null
            Write-Information "Could not read the mailbox settings for $UserID : $($_.Exception.Message)"
        }

        # Without routing to the mailbox's server this call takes ~16 s; the anchor routes only, the object id still selects the mailbox
        $Anchor = @{ 'X-AnchorMailbox' = "Oid:$UserID@$((Get-Tenants -TenantFilter $TenantFilter).customerId)" }
        $StatsRequest = New-GraphGetRequest -uri "https://outlook.office365.com/adminapi/beta/$($TenantFilter)/Mailbox('$($UserID)')/Exchange.GetMailboxStatistics()" -Tenantid $TenantFilter -scope ExchangeOnline -noPagination $true -extraHeaders $Anchor


        # Handle ArchiveEnabled and AutoExpandingArchiveEnabled
        try {
            if ($MailboxDetailedRequest.ArchiveGuid -ne '00000000-0000-0000-0000-000000000000') {
                $ArchiveEnabled = $true
            } else {
                $ArchiveEnabled = $false
            }

            $AutoExpandingArchiveState = Get-CIPPAutoExpandingArchiveState -MailboxAutoExpandingArchiveEnabled $MailboxDetailedRequest.AutoExpandingArchiveEnabled -OrgAutoExpandingArchiveEnabled $OrgConfig.AutoExpandingArchiveEnabled
            $AutoExpandingArchiveEnabled = $AutoExpandingArchiveState.AutoExpandingArchive
            $AutoExpandingArchiveScope = $AutoExpandingArchiveState.AutoExpandingArchiveScope
        } catch {
            $ArchiveEnabled = $false
            $ArchiveSizeRequest = @{
                TotalItemSize = '0'
                ItemCount     = '0'
            }
        }


        # Determine if the user is blocked for spam
        if ($BlockedSender -and $BlockedSender.Count -gt 0) {
            $BlockedForSpam = $true
        } else {
            $BlockedForSpam = $false
        }
    } catch {
        Write-Error "Failed Fetching Data $($_.Exception.message): $($_.InvocationInfo.ScriptLineNumber)"
    }

    # Parse permissions

    #Implemented as an ArrayList that uses .add().
    $ParsedPerms = [System.Collections.ArrayList]::new()
    foreach ($PermSet in @($PermsRequest, $PermsRequest2)) {
        foreach ($Perm in $PermSet) {
            # Check if Trustee or User is not NT AUTHORITY\SELF
            $user = $Perm.Trustee ? $Perm.Trustee : $Perm.User
            if ($user -and $user -ne 'NT AUTHORITY\SELF') {
                $null = $ParsedPerms.Add([PSCustomObject]@{
                        User         = $user
                        AccessRights = ($Perm.AccessRights) -join ', '
                    })
            }
        }
    }
    # Exchange returns send-on-behalf trustees and the forwarding target as Entra object ids; resolve only the
    # ones this mailbox references, from the users cache first and Graph for the rest
    $UpnById = @{}
    $ReferencedIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($Value in @($MailboxDetailedRequest.GrantSendOnBehalfTo; $MailboxDetailedRequest.ForwardingAddress)) {
        if ($Value -as [guid]) { $null = $ReferencedIds.Add([string]$Value) }
    }
    foreach ($Id in $ReferencedIds) {
        try {
            # One id per call keeps it a point read; OR-ed row keys scan the whole tenant partition
            foreach ($CachedUser in @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'Users' -Id $Id -Fields 'id', 'userPrincipalName')) {
                if ($CachedUser.userPrincipalName) { $UpnById[$Id] = $CachedUser.userPrincipalName }
            }
        } catch {
            Write-Information "Could not read cached user $Id`: $($_.Exception.Message)"
        }
    }
    $UncachedIds = @($ReferencedIds.Where({ -not $UpnById.ContainsKey($_) }))
    if ($UncachedIds.Count -gt 0) {
        try {
            $Body = ConvertTo-Json -Compress -InputObject @{ ids = $UncachedIds; types = @('user') }
            $Resolved = New-GraphPOSTRequest -uri 'https://graph.microsoft.com/v1.0/directoryObjects/getByIds?$select=id,userPrincipalName' -tenantid $TenantFilter -body $Body
            foreach ($Object in @($Resolved.value)) { if ($Object.id) { $UpnById[[string]$Object.id] = $Object.userPrincipalName } }
        } catch {
            Write-Information "Could not resolve mailbox trustee ids for $UserID`: $($_.Exception.Message)"
        }
    }

    foreach ($Trustee in @($MailboxDetailedRequest.GrantSendOnBehalfTo)) {
        if (-not $Trustee) { continue }
        $null = $ParsedPerms.Add([PSCustomObject]@{
                User         = $UpnById[[string]$Trustee] ? $UpnById[[string]$Trustee] : $Trustee
                AccessRights = 'SendOnBehalf'
            })
    }
    if ($ParsedPerms.Count -eq 0) {
        $ParsedPerms = @()
    }

    # Get forwarding address - lazy load contacts only if needed
    $ForwardingAddress = $null
    $ForwardingContact = $null
    if ($MailboxDetailedRequest.ForwardingSmtpAddress) {
        # External forwarding
        $ForwardingAddress = $MailboxDetailedRequest.ForwardingSmtpAddress -replace '^smtp:', ''
    } elseif ($MailboxDetailedRequest.ForwardingAddress) {
        # Internal forwarding
        $rawAddress = $MailboxDetailedRequest.ForwardingAddress

        if ($rawAddress -match '@') {
            # Already an email address
            $ForwardingAddress = $rawAddress
        } else {
            # A user first: by object id (resolved above) or, for older values, by alias
            $matchedUser = if ($rawAddress -as [guid]) {
                $UpnById[[string]$rawAddress]
            } else {
                try {
                    (New-GraphGetRequest -tenantid $TenantFilter -uri "https://graph.microsoft.com/v1.0/users?`$filter=mailNickname eq '$($rawAddress -replace "'", "''")'&`$select=userPrincipalName").userPrincipalName
                } catch { $null }
            }

            if ($matchedUser) {
                $ForwardingAddress = $matchedUser
            } else {
                # Query for the specific contact only
                try {
                    # Escape single quotes in the filter value
                    $escapedAddress = $rawAddress -replace "'", "''"
                    $escapedNickname = $rawAddress -replace "'", "''" -replace ' ', ''
                    $filterQuery = "displayName eq '$escapedAddress' or mailNickname eq '$escapedNickname'"
                    $contactUri = "https://graph.microsoft.com/beta/contacts?`$filter=$filterQuery&`$select=id,displayName,mail,mailNickname"

                    $matchedContacts = New-GraphGetRequest -tenantid $TenantFilter -uri $contactUri

                    if ($matchedContacts -and $matchedContacts.Count -gt 0) {
                        $ForwardingAddress = $matchedContacts[0].mail
                        $ForwardingContact = $matchedContacts[0] | Select-Object id, displayName, mail
                    } else {
                        $ForwardingAddress = $rawAddress
                    }
                } catch {
                    $ForwardingAddress = $rawAddress
                }
            }
        }
    }

    $ProhibitSendQuotaString = $MailboxDetailedRequest.ProhibitSendQuota -split ' '
    $ProhibitSendReceiveQuotaString = $MailboxDetailedRequest.ProhibitSendReceiveQuota -split ' '
    $TotalItemSizeString = $StatsRequest.TotalItemSize -split ' '

    $ProhibitSendQuota = try { [math]::Round([float]($ProhibitSendQuotaString[0]), 2) } catch { 0 }
    $ProhibitSendReceiveQuota = try { [math]::Round([float]($ProhibitSendReceiveQuotaString[0]), 2) } catch { 0 }

    $ItemSizeType = '1{0}' -f ($TotalItemSizeString[1] ?? 'Gb')
    $TotalItemSize = try { [math]::Round([float]($TotalItemSizeString[0]) / $ItemSizeType, 2) } catch { 0 }

    if ($ArchiveEnabled -eq $true) {
        if ($UseCachedArchiveStats) {
            # The reporting DB stores ArchiveSize as a byte count and ArchiveItemCount as an integer.
            $TotalArchiveItemSize = try { [math]::Round([float]$CachedMailbox.ArchiveSize / 1GB, 2) } catch { 0 }
            $TotalArchiveItemCount = try { [math]::Round([float]$CachedMailbox.ArchiveItemCount, 2) } catch { 0 }
        } else {
            $TotalArchiveItemSizeString = (Get-ExoOnlineStringBytes -SizeString $ArchiveSizeRequest.TotalItemSize) / 1GB
            $TotalArchiveItemSize = try { [math]::Round([float]($TotalArchiveItemSizeString[0]), 2) } catch { 0 }
            $TotalArchiveItemCount = try { [math]::Round($ArchiveSizeRequest.ItemCount, 2) } catch { 0 }
        }
    }

    # Parse InPlaceHolds to determine hold types if available
    $InPlaceHold = $false
    $EDiscoveryHold = $false
    $PurviewRetentionHold = $false
    $ExcludedFromOrgWideHold = $false

    # Check if InPlaceHolds property exists and has values
    if ($MailboxDetailedRequest.InPlaceHolds) {
        foreach ($hold in $MailboxDetailedRequest.InPlaceHolds) {
            # eDiscovery hold - starts with UniH
            if ($hold -like 'UniH*') {
                $EDiscoveryHold = $true
            }
            # In-Place Hold - no prefix or starts with cld
            # Check if it doesn't match any of the other known prefixes
            elseif (($hold -like 'cld*' -or
                    ($hold -notlike 'UniH*' -and
                    $hold -notlike 'mbx*' -and
                    $hold -notlike 'skp*' -and
                    $hold -notlike '-mbx*'))) {
                $InPlaceHold = $true
            }
            # Microsoft Purview retention policy - starts with mbx or skp
            elseif ($hold -like 'mbx*' -or $hold -like 'skp*') {
                $PurviewRetentionHold = $true
            }
            # Excluded from organization-wide Microsoft Purview retention policy - starts with -mbx
            elseif ($hold -like '-mbx*') {
                $ExcludedFromOrgWideHold = $true
            }
        }
    }

    # A null mailbox value inherits the tenant default, read from the cached transport config; a failed lookup stays unknown.
    $SmtpClientAuthenticationDisabled = $CASRequest.SmtpClientAuthenticationDisabled
    $SmtpClientAuthenticationInherited = $false
    if ($null -ne $CASRequest -and $null -ne @($CASRequest)[0].PSObject.Properties['SmtpClientAuthenticationDisabled'] -and $null -eq $SmtpClientAuthenticationDisabled) {
        try {
            $CachedTransportConfig = @(New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'ExoTransportConfig')[0]
            if ($null -ne $CachedTransportConfig.SmtpClientAuthenticationDisabled) {
                $SmtpClientAuthenticationDisabled = [bool]$CachedTransportConfig.SmtpClientAuthenticationDisabled
                $SmtpClientAuthenticationInherited = $true
            }
        } catch {
            $SmtpClientAuthenticationDisabled = $null
        }
    }

    # Build the GraphRequest object
    $GraphRequest = [ordered]@{
        ForwardAndDeliver                = $MailboxDetailedRequest.DeliverToMailboxAndForward
        ForwardingAddress                = $ForwardingAddress
        ForwardingContact                = $ForwardingContact
        LitigationHold                   = $MailboxDetailedRequest.LitigationHoldEnabled
        RetentionHold                    = $MailboxDetailedRequest.RetentionHoldEnabled
        ComplianceTagHold                = $MailboxDetailedRequest.ComplianceTagHoldApplied
        InPlaceHold                      = $InPlaceHold
        EDiscoveryHold                   = $EDiscoveryHold
        PurviewRetentionHold             = $PurviewRetentionHold
        ExcludedFromOrgWideHold          = $ExcludedFromOrgWideHold
        HiddenFromAddressLists           = $MailboxDetailedRequest.HiddenFromAddressListsEnabled
        EWSEnabled                       = $CASRequest.EwsEnabled
        MailboxMAPIEnabled               = $CASRequest.MAPIEnabled
        MailboxOWAEnabled                = $CASRequest.OWAEnabled
        MailboxImapEnabled               = $CASRequest.ImapEnabled
        MailboxPopEnabled                = $CASRequest.PopEnabled
        MailboxActiveSyncEnabled         = $CASRequest.ActiveSyncEnabled
        SmtpClientAuthenticationDisabled = $SmtpClientAuthenticationDisabled
        SmtpClientAuthenticationInherited = $SmtpClientAuthenticationInherited
        Permissions                      = @($ParsedPerms)
        ProhibitSendQuota                = $ProhibitSendQuota
        ProhibitSendReceiveQuota         = $ProhibitSendReceiveQuota
        ItemCount                        = [math]::Round($StatsRequest.ItemCount, 2)
        TotalItemSize                    = $TotalItemSize
        TotalArchiveItemSize             = $TotalArchiveItemSize
        TotalArchiveItemCount            = $TotalArchiveItemCount
        BlockedForSpam                   = $BlockedForSpam
        FocusedInbox                     = $FocusedInboxRequest.FocusedInboxOn
        MessageConfiguration             = [PSCustomObject]@{
            MailSendUndoInterval         = $MessageConfigRequest.MailSendUndoInterval
            AlwaysShowFrom               = $MessageConfigRequest.AlwaysShowFrom
            AlwaysShowBcc                = $MessageConfigRequest.AlwaysShowBcc
            CheckForForgottenAttachments = $MessageConfigRequest.CheckForForgottenAttachments
            IsReplyAllTheDefaultResponse = $MessageConfigRequest.IsReplyAllTheDefaultResponse
            DefaultFormat                = $MessageConfigRequest.DefaultFormat
            ReadReceiptResponse          = $MessageConfigRequest.ReadReceiptResponse
            LinkPreviewEnabled           = $MessageConfigRequest.LinkPreviewEnabled
            DefaultFontName              = $MessageConfigRequest.DefaultFontName
            DefaultFontSize              = $MessageConfigRequest.DefaultFontSize
            DefaultFontColor             = $MessageConfigRequest.DefaultFontColor
        }
        RegionalConfiguration            = [PSCustomObject]@{
            Language             = $MailboxSettings.language.displayName
            Locale               = $MailboxSettings.language.locale
            TimeZone             = $MailboxSettings.timeZone
            WorkDays             = @($MailboxSettings.workingHours.daysOfWeek | Where-Object { $_ })
            WorkingHoursStart    = "$($MailboxSettings.workingHours.startTime)" -replace '^(\d\d:\d\d).*', '$1'
            WorkingHoursEnd      = "$($MailboxSettings.workingHours.endTime)" -replace '^(\d\d:\d\d).*', '$1'
            WorkingHoursTimeZone = $MailboxSettings.workingHours.timeZone.name
        }
        ArchiveMailBox                   = $ArchiveEnabled
        AutoExpandingArchive             = $AutoExpandingArchiveEnabled
        AutoExpandingArchiveScope        = $AutoExpandingArchiveScope
        RecipientTypeDetails             = $MailboxDetailedRequest.RecipientTypeDetails
        Mailbox                          = $MailboxDetailedRequest
        RetentionPolicy                  = $MailboxDetailedRequest.RetentionPolicy
        MailboxActionsData               = ($MailboxDetailedRequest | Select-Object id, ExchangeGuid, ArchiveGuid, WhenSoftDeleted,
            @{ Name = 'UPN'; Expression = { $_.'UserPrincipalName' } },
            @{ Name = 'displayName'; Expression = { $_.'DisplayName' } },
            @{ Name = 'primarySmtpAddress'; Expression = { $_.'PrimarySMTPAddress' } },
            @{ Name = 'recipientType'; Expression = { $_.'RecipientType' } },
            @{ Name = 'recipientTypeDetails'; Expression = { $_.'RecipientTypeDetails' } },
            @{ Name = 'AdditionalEmailAddresses'; Expression = { ($_.'EmailAddresses' | Where-Object { $_ -clike 'smtp:*' }).Replace('smtp:', '') -join ', ' } },
            @{ Name = 'ForwardingSmtpAddress'; Expression = { $_.'ForwardingSmtpAddress' -replace 'smtp:', '' } },
            @{ Name = 'InternalForwardingAddress'; Expression = { $_.'ForwardingAddress' } },
            DeliverToMailboxAndForward,
            HiddenFromAddressListsEnabled,
            ExternalDirectoryObjectId,
            IsDirSynced,
            IsExchangeCloudManaged,
            MessageCopyForSendOnBehalfEnabled,
            MessageCopyForSentAsEnabled,
            LitigationHoldEnabled,
            LitigationHoldDate,
            LitigationHoldDuration,
            @{ Name = 'LicensedForLitigationHold'; Expression = { ($_.PersistedCapabilities -contains 'EXCHANGE_S_ARCHIVE_ADDON' -or $_.PersistedCapabilities -contains 'BPOS_S_ArchiveAddOn' -or $_.PersistedCapabilities -contains 'EXCHANGE_S_ENTERPRISE' -or $_.PersistedCapabilities -contains 'BPOS_S_DlpAddOn' -or $_.PersistedCapabilities -contains 'BPOS_S_Enterprise') } },
            ComplianceTagHoldApplied,
            RetentionHoldEnabled,
            InPlaceHolds)
    } # Select statement taken from ListMailboxes to save a EXO request. If updated here, update in ListMailboxes as well.

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = @($GraphRequest)
        })
}
