function Send-CIPPScheduledTaskAlert {
    <#
    .SYNOPSIS
        Send post-execution alerts for scheduled tasks

    .DESCRIPTION
        Handles sending alerts (PSA, Email, Webhook, Push) for scheduled task completion

    .PARAMETER Results
        The results to send in the alert

    .PARAMETER TaskInfo
        The task information from the ScheduledTasks table

    .PARAMETER TenantFilter
        The tenant filter for the task

    .PARAMETER TaskType
        The type of task (default: 'Scheduled Task')

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Results,

        [Parameter(Mandatory = $true)]
        $TaskInfo,

        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,

        [Parameter(Mandatory = $false)]
        [string]$TaskType = 'Scheduled Task',

        [Parameter(Mandatory = $false)]
        $Attachments
    )

    function Format-AlertCellValue {
        <#
            ConvertTo-Html stringifies non-primitive property values with .ToString(),
            which renders nested collections/objects as .NET type names like
            'System.Collections.Generic.List`1[System.Object]'. Flatten them to
            readable text instead. '[[BR]]' survives ConvertTo-Html's HTML encoding
            and is swapped for <br /> after the fragment is generated.
        #>
        param($Value, [int]$Depth = 0)
        if ($null -eq $Value) { return '' }
        if ($Value -is [string]) { return $Value }
        if ($Value -is [datetime]) { return $Value.ToString('yyyy-MM-dd HH:mm:ss') }
        if ($Value -is [bool] -or $Value.GetType().IsPrimitive -or $Value -is [decimal]) { return "$Value" }
        if ($Depth -ge 3) { return "$(try { $Value | ConvertTo-Json -Compress -Depth 5 } catch { $Value })" }
        if ($Value -is [System.Collections.IDictionary]) {
            return (@($Value.GetEnumerator() | ForEach-Object { "$($_.Key): $(Format-AlertCellValue -Value $_.Value -Depth ($Depth + 1))" }) -join '[[BR]]')
        }
        if ($Value -is [System.Collections.IEnumerable]) {
            return (@($Value | ForEach-Object { Format-AlertCellValue -Value $_ -Depth ($Depth + 1) }) -join '[[BR]]')
        }
        $Props = @($Value.PSObject.Properties)
        if ($Props.Count -gt 0) {
            return (@($Props | ForEach-Object { "$($_.Name): $(Format-AlertCellValue -Value $_.Value -Depth ($Depth + 1))" }) -join '[[BR]]')
        }
        return "$Value"
    }

    function ConvertTo-AlertDisplayRow {
        # Normalizes a result row for ConvertTo-Html: hashtables become objects (so they
        # render as columns instead of Keys/Values/Count) and every value is flattened.
        param($Row)
        if ($null -eq $Row -or $Row -is [string]) { return $Row }
        $Display = [ordered]@{}
        if ($Row -is [System.Collections.IDictionary]) {
            foreach ($Key in $Row.Keys) { $Display[[string]$Key] = Format-AlertCellValue -Value $Row[$Key] -Depth 1 }
        } else {
            foreach ($Prop in $Row.PSObject.Properties) { $Display[$Prop.Name] = Format-AlertCellValue -Value $Prop.Value -Depth 1 }
        }
        [pscustomobject]$Display
    }

    function Get-AlertSnoozeLinksHtml {
        <#
            Builds the "Snooze Individual Alerts" block for a set of result rows. Generated per
            row-set rather than once for the whole alert so the per-user PSA split further down
            can emit the buttons for just that user's rows - it rebuilds the ticket body from the
            grouped rows, which used to drop the snooze buttons entirely (#165).
            Returns an empty string when there is nothing to render or generation fails, so a
            broken row can never cost the caller its alert.
        #>
        param($Rows, [string]$CIPPURL, [string]$CmdletName, [string]$Tenant)

        if ([string]::IsNullOrWhiteSpace($CIPPURL)) { return '' }
        $Items = @($Rows)
        if ($Items.Count -eq 0 -or $Items[0] -is [string]) { return '' }

        try {
            $EncodedCmdlet = [System.Web.HttpUtility]::UrlEncode($CmdletName)
            $EncodedTenant = [System.Web.HttpUtility]::UrlEncode($Tenant)
            $SnoozeLinksHtml = [System.Collections.Generic.List[string]]::new()
            $SnoozeLinksHtml.Add(@'
<div style="margin:20px 0;padding:20px;border-left:4px solid #ff9800;">
<h4 style="margin-top:0;color:#ff9800;">Snooze Individual Alerts</h4>
<p style="margin:0 0 12px;font-size:13px;">Click a button to snooze that specific alert item. You will need to be signed in to CIPP.</p>
'@)
            foreach ($ResultItem in $Items) {
                $HashResult = Get-AlertContentHash -AlertItem $ResultItem
                $ItemPreview = [System.Web.HttpUtility]::HtmlEncode($HashResult.ContentPreview)
                # The snooze hashes only the key field, so the link carries just that rather than the whole item
                $LinkItem = if ($HashResult.KeyField) { @{ $HashResult.KeyField = $ResultItem.($HashResult.KeyField) } } else { $ResultItem }
                $EncodedData = [System.Web.HttpUtility]::UrlEncode(($LinkItem | ConvertTo-Json -Compress -Depth 5))
                $BaseLink = "${CIPPURL}/cipp/snooze-alert?cmdlet=${EncodedCmdlet}&tenant=${EncodedTenant}&data=${EncodedData}"
                $SnoozeLinksHtml.Add(@"
<table cellpadding="0" cellspacing="0" border="0" width="100%" style="margin-bottom:12px;border-bottom:1px solid #e0e0e0;padding-bottom:12px;">
<tr><td style="font-size:13px;padding:0 0 8px 0;font-weight:600;">$ItemPreview</td></tr>
<tr><td style="padding:0;">
<table cellpadding="0" cellspacing="0" border="0"><tr>
<td style="padding:0 6px 0 0;"><table cellpadding="0" cellspacing="0" border="0"><tr><td style="background-color:#0078d4;padding:6px 14px;"><a href="${BaseLink}&duration=7" style="color:#ffffff;font-size:12px;font-weight:600;text-decoration:none;white-space:nowrap;">7 Days</a></td></tr></table></td>
<td style="padding:0 6px 0 0;"><table cellpadding="0" cellspacing="0" border="0"><tr><td style="background-color:#0078d4;padding:6px 14px;"><a href="${BaseLink}&duration=14" style="color:#ffffff;font-size:12px;font-weight:600;text-decoration:none;white-space:nowrap;">14 Days</a></td></tr></table></td>
<td style="padding:0 6px 0 0;"><table cellpadding="0" cellspacing="0" border="0"><tr><td style="background-color:#ff9800;padding:6px 14px;"><a href="${BaseLink}&duration=30" style="color:#ffffff;font-size:12px;font-weight:600;text-decoration:none;white-space:nowrap;">30 Days</a></td></tr></table></td>
<td style="padding:0;"><table cellpadding="0" cellspacing="0" border="0"><tr><td style="background-color:#d32f2f;padding:6px 14px;"><a href="${BaseLink}&duration=90" style="color:#ffffff;font-size:12px;font-weight:600;text-decoration:none;white-space:nowrap;">90 Days</a></td></tr></table></td>
</tr></table>
</td></tr>
</table>
"@)
            }
            $SnoozeLinksHtml.Add('</div>')
            return $SnoozeLinksHtml -join ''
        } catch {
            Write-Information "Failed to generate snooze links: $($_.Exception.Message)"
            return ''
        }
    }

    # One outcome per delivery attempt (Channel, Result), returned so the caller can keep it with the task.
    $Outcomes = [System.Collections.Generic.List[object]]::new()

    try {
        Write-Information "Sending post-execution alerts for task $($TaskInfo.Name)"

        # The severity this notification goes out with: the configured one, raised by how often the alert
        # has notified for this tenant inside its escalation window. This run's history row is already written.
        $Severity = [string]$TaskInfo.Severity
        $Occurrences = 0
        if ($Severity -and $TaskInfo.SeverityEscalation) {
            try {
                $WindowHours = [double]($TaskInfo.SeverityEscalation | ConvertFrom-Json).WindowHours
                $Cutoff = [datetime]::UtcNow.AddHours(-$WindowHours)
                $CutoffUnix = [datetimeoffset]::new($Cutoff).ToUnixTimeSeconds()
                $HistoryTable = Get-CIPPTable -tablename 'AlertRunHistory'
                $SafeTask = ConvertTo-CIPPODataFilterValue -Value ([string]$TaskInfo.RowKey) -Type String
                $SafeHistoryTenant = ConvertTo-CIPPODataFilterValue -Value $TenantFilter -Type String
                # ponytail: reads the run rows of every day partition in the window; keep a per-alert counter row if this shows in traces
                $HistoryFilter = "PartitionKey ge '$($Cutoff.ToString('yyyyMMdd'))' and PartitionKey lt 'A' and TaskId eq '$SafeTask' and Tenant eq '$SafeHistoryTenant'"
                $Runs = Get-CIPPAzDataTableEntity @HistoryTable -Filter $HistoryFilter -Property ExecutedTime, New, Reopened, Continuing
                $Notified = @($Runs | Where-Object { [int64]$_.ExecutedTime -ge $CutoffUnix -and (([int]$_.New + [int]$_.Reopened) -gt 0 -or ($TaskInfo.AlertReNotify -eq $true -and [int]$_.Continuing -gt 0)) })
                $Occurrences = [Math]::Max(1, $Notified.Count)
                $Severity = Get-CIPPAlertSeverity -Severity $Severity -Escalation $TaskInfo.SeverityEscalation -Occurrences $Occurrences
                Write-Information "Alert severity for $($TaskInfo.Name) / $TenantFilter is $Severity after $Occurrences occurrence(s) in $WindowHours hour(s)"
            } catch {
                Write-Information "Could not work out the escalated severity for $($TaskInfo.Name): $($_.Exception.Message)"
            }
        }

        # Use attachments from parameter, or extract from structured results as fallback
        $TaskAttachments = $Attachments
        if (-not $TaskAttachments) {
            if ($Results -is [hashtable] -and $Results.ContainsKey('TaskAttachments')) {
                $TaskAttachments = $Results.TaskAttachments
                $Results = $Results.Results
            } elseif ($Results -is [PSCustomObject] -and $null -ne $Results.TaskAttachments) {
                $TaskAttachments = $Results.TaskAttachments
                $Results = $Results.Results
            }
        }

        # Get tenant information
        $TenantInfo = Get-Tenants -TenantFilter $TenantFilter

        # Build HTML with adaptive table styling
        $TableDesign = '<style>table.adaptiveTable{border:1px solid currentColor;background-color:transparent;width:100%;text-align:left;border-collapse:collapse;opacity:0.9}table.adaptiveTable td,table.adaptiveTable th{border:1px solid currentColor;padding:8px 6px;opacity:0.8}table.adaptiveTable tbody td{font-size:13px}table.adaptiveTable tr:nth-child(even){background-color:rgba(128,128,128,0.1)}table.adaptiveTable thead{background-color:rgba(128,128,128,0.2);border-bottom:2px solid currentColor}table.adaptiveTable thead th{font-size:15px;font-weight:700;border-left:1px solid currentColor}table.adaptiveTable thead th:first-child{border-left:none}table.adaptiveTable tfoot{font-size:14px;font-weight:700;background-color:rgba(128,128,128,0.1);border-top:2px solid currentColor}table.adaptiveTable tfoot td{font-size:14px}@media (prefers-color-scheme: dark){table.adaptiveTable{opacity:0.95}table.adaptiveTable tr:nth-child(even){background-color:rgba(255,255,255,0.05)}table.adaptiveTable thead{background-color:rgba(255,255,255,0.1)}table.adaptiveTable tfoot{background-color:rgba(255,255,255,0.05)}}</style>'
        # Scripted alerts store Name as "{tenant labels}: {subject}". That list must not appear in
        # per-tenant PSA/email bodies - Tenant is already on the next line. Prefer CustomSubject,
        # else strip the leading scope for Alert deliveries, else keep the full Name.
        $CustomSubject = [string]$TaskInfo.CustomSubject
        if ($CustomSubject -match '%') {
            $SubjectResultCount = if ($Results -is [array]) { $Results.Count } else { 1 }
            $CustomSubject = Get-CIPPTextReplacement -Text ($CustomSubject -replace '%resultcount%', "$SubjectResultCount") -TenantFilter $TenantFilter
        }
        $DisplayTitle = if (![string]::IsNullOrWhiteSpace($CustomSubject)) {
            $CustomSubject
        } elseif ($TaskType -eq 'Alert' -and "$($TaskInfo.Name)" -match '^[^:]+:\s*(.+)$') {
            $Matches[1].Trim()
        } else {
            [string]$TaskInfo.Name
        }
        $EncodedTaskName = [System.Web.HttpUtility]::HtmlEncode($DisplayTitle)
        $EncodedTenantName = [System.Web.HttpUtility]::HtmlEncode($TenantFilter)
        $EscalatedHtml = if ($Severity -and $Severity -ne [string]$TaskInfo.Severity) { " (raised from $([System.Web.HttpUtility]::HtmlEncode([string]$TaskInfo.Severity)) after $Occurrences occurrences)" } else { '' }
        $SeverityHtml = if ($Severity) { "<p style=`"margin:2px 0 0;font-size:13px;opacity:0.75;`">Severity: <strong>$([System.Web.HttpUtility]::HtmlEncode($Severity))</strong>$EscalatedHtml</p>" } else { '' }
        $AlertHeader = "<div style=`"margin:0 0 14px;`"><p style=`"margin:0 0 2px;font-size:15px;font-weight:600;`">$EncodedTaskName</p><p style=`"margin:0;font-size:13px;opacity:0.75;`">Tenant: <strong>$EncodedTenantName</strong></p>$SeverityHtml</div>"
        # Commands that also serve an HTTP caller return a single row carrying the result lines plus
        # the extras that caller needs - New-CIPPUserTask hands back Results alongside Username,
        # Password, CopyFrom and the whole Graph user object. Rendered as one row that becomes a
        # column per key, so the readable lines end up squeezed beside a flattened Graph object.
        # Split it instead: the result lines become the table, the rest follows underneath. Nothing
        # is dropped, and $Results itself is untouched so the webhook payload and the stored task
        # results keep the exact shape they have always had.
        $EnvelopeRow = $null
        if (@($Results).Count -eq 1) {
            $SingleRow = @($Results)[0]
            if ($null -ne $SingleRow -and $SingleRow -isnot [string]) {
                $RowProps = @($SingleRow.PSObject.Properties)
                if ($RowProps.Count -gt 1 -and $RowProps.Name -contains 'Results') { $EnvelopeRow = $SingleRow }
            }
        }

        $FinalResults = if ($EnvelopeRow) {
            @($EnvelopeRow.Results) | ConvertTo-Html -Fragment -Property @{ l = 'Results'; e = { $_ } }
        } elseif ($Results -is [array] -and $Results[0] -is [string]) {
            $Results | ConvertTo-Html -Fragment -Property @{ l = 'Text'; e = { $_ } }
        } else {
            $Results | ForEach-Object { ConvertTo-AlertDisplayRow -Row $_ } | ConvertTo-Html -Fragment
        }
        $TableHtml = $FinalResults -replace '\[\[BR\]\]', '<br />' -replace '<table>', "$AlertHeader $TableDesign<table class=adaptiveTable>" | Out-String

        # Everything the envelope carried besides the result lines, as field/value rows below the
        # table rather than as extra columns beside it.
        $ExtraBlock = ''
        if ($EnvelopeRow) {
            $ExtraRows = foreach ($Prop in $EnvelopeRow.PSObject.Properties) {
                if ($Prop.Name -eq 'Results') { continue }
                [pscustomobject]@{ Field = $Prop.Name; Value = (Format-AlertCellValue -Value $Prop.Value -Depth 1) }
            }
            if ($ExtraRows) {
                $ExtraHtml = @($ExtraRows) | ConvertTo-Html -Fragment
                $ExtraHtml = $ExtraHtml -replace '\[\[BR\]\]', '<br />' -replace '<table>', '<table class=adaptiveTable>' | Out-String
                $ExtraBlock = "<p style=`"margin:16px 0 4px;font-size:13px;font-weight:600;opacity:0.75;`">Additional detail</p>$ExtraHtml"
            }
        }

        # For alert tasks, add per-row snooze links. The resolved URL is kept in scope so the
        # per-user PSA split below can build the same block from each user's own rows.
        $SnoozeCIPPURL = $null
        $SnoozeHtml = ''
        if ($TaskType -eq 'Alert' -and $Results -is [array] -and $Results.Count -gt 0 -and $Results[0] -isnot [string]) {
            try {
                $CippConfigTable = Get-CippTable -tablename Config
                $CippConfig = Get-CIPPAzDataTableEntity @CippConfigTable -Filter "PartitionKey eq 'InstanceProperties' and RowKey eq 'CIPPURL'"
                $SnoozeCIPPURL = if ($CippConfig.Value) { 'https://{0}' -f $CippConfig.Value } else { $null }
                $SnoozeHtml = Get-AlertSnoozeLinksHtml -Rows $Results -CIPPURL $SnoozeCIPPURL -CmdletName $TaskInfo.Command -Tenant $TenantFilter
            } catch {
                Write-Information "Failed to resolve CIPP URL for snooze links: $($_.Exception.Message)"
            }
        }

        # Add alert comment if available. Held separately so the per-user PSA split can re-attach
        # it to each rebuilt ticket body.
        $AlertCommentHtml = ''
        if ($TaskInfo.AlertComment) {
            $AlertComment = $TaskInfo.AlertComment

            # Replace %resultcount% variable
            if ($AlertComment -match '%resultcount%') {
                $resultCount = if ($Results -is [array]) { $Results.Count } else { 1 }
                $AlertComment = $AlertComment -replace '%resultcount%', "$resultCount"
            }

            # Replace other variables
            $AlertComment = Get-CIPPTextReplacement -Text $AlertComment -TenantFilter $TenantFilter
            $AlertComment = $AlertComment -replace '(?<![="''>])(https?://[^\s<"'']*[^\s<"''.,;:!?)])', '<a href="$1">$1</a>' -replace '\r?\n', '<br>'
            $AlertCommentHtml = "<div style='background-color: transparent; border-left: 4px solid #007bff; padding: 15px; margin: 15px 0;'><h4 style='margin-top: 0; color: #007bff;'>Alert Information</h4><p style='margin-bottom: 0;'>$AlertComment</p></div>"
        }
        $HTML = -join ($TableHtml, $ExtraBlock, $SnoozeHtml, $AlertCommentHtml)

        # Build title — honor CustomSubject if set on the task row, otherwise use DisplayTitle
        # so multi-tenant alert Names do not leak other client labels into the ticket subject.
        $title = if (![string]::IsNullOrWhiteSpace($CustomSubject)) {
            "$CustomSubject - $TenantFilter"
        } else {
            "$TaskType - $TenantFilter - $DisplayTitle"
        }
        if ($TaskInfo.Reference) {
            $title = "$title - Reference: $($TaskInfo.Reference)"
        }

        Write-Information 'Scheduler: Sending the results to configured targets.'

        $NotificationTable = Get-CIPPTable -TableName SchedulerConfig
        $NotificationFilter = "RowKey eq 'CippNotifications' and PartitionKey eq 'CippNotifications'"
        $NotificationConfig = [pscustomobject](Get-CIPPAzDataTableEntity @NotificationTable -Filter $NotificationFilter)
        $UseStandardizedSchema = [boolean]$NotificationConfig.UseStandardizedSchema
        $TaskParameters = $TaskInfo.Parameters
        if ($TaskParameters -is [string] -and $TaskParameters) {
            try { $TaskParameters = $TaskParameters | ConvertFrom-Json -ErrorAction Stop } catch { $TaskParameters = $null }
        }
        $ExecutingUser = $TaskParameters.Headers.'x-ms-client-principal-name'

        # Send to configured alert targets
        switch -wildcard ($TaskInfo.PostExecution) {
            '*psa*' {
                $PsaSplitSent = $false
                $TaskAffectedUser = $null
                $TaskAffectedDevice = $null
                # Per-task PSA ticket priority (configured on the alert) overrides the global
                # HaloPSA.DefaultPriority. Empty on tasks saved before this field existed, in which
                # case New-HaloPSATicket falls back to the integration default. Read here rather
                # than inside the try so the consolidated fallback path below can use it even when
                # the affected-user resolution throws.
                $TaskPsaPriority = $TaskInfo.PsaTicketPriority
                # An escalation step the alert has reached can raise the ticket priority too.
                if ($Occurrences) {
                    $EscalatedPsaPriority = Get-CIPPAlertSeverity -Escalation $TaskInfo.SeverityEscalation -Occurrences $Occurrences -PsaTicketPriority
                    if ($EscalatedPsaPriority) { $TaskPsaPriority = $EscalatedPsaPriority }
                }
                # A task can name the ticket the work came from, either explicitly (PsaTicketId, set
                # from the ticket box on the wizards) or inside its free-text reference. Both travel
                # with the alert so a PSA that recognises them can add the result to that ticket
                # rather than opening a new one; the extension decides which wins. Every PSA call
                # below carries them, so a split task's per-user notes land on the same ticket.
                $PsaReference = $TaskInfo.Reference
                $PsaTicketId = $TaskInfo.PsaTicketId
                # Consolidate on the task's identity rather than the visible title, so rewording
                # the title does not open a second ticket for the same task.
                $PsaTaskKey = if ($TaskInfo.RowKey) { $TaskInfo.RowKey } else { $TaskInfo.Name }
                $PsaConsolidationKey = if ($PsaTaskKey) { "$TenantFilter|$PsaTaskKey" } else { $null }
                try {
                    $ExtConfigTable = Get-CIPPTable -TableName Extensionsconfig
                    $ExtConfig = (Get-CIPPAzDataTableEntity @ExtConfigTable).config | ConvertFrom-Json -ErrorAction SilentlyContinue
                    $HaloConfig = $ExtConfig.HaloPSA
                    $NinjaConfig = $ExtConfig.NinjaOne
                    $PsaLinkingAvailable = ($HaloConfig -and $HaloConfig.Enabled) -or ($NinjaConfig.Enabled -and $NinjaConfig.TicketingEnabled)

                    if ($PsaLinkingAvailable) {
                        # Resolve an affected user from the scheduled task's own parameters first.
                        # User-targeted tasks (Edit user, license changes, sign-in state) carry the
                        # user in Parameters while their results often have no UPN column. A UPN-like
                        # value maps to UPN, a GUID to AzureOID; New-CippExtAlert resolves the rest
                        # via Graph. Placeholder values (%userid%) from trigger tasks are skipped.
                        $UserUpn = $null
                        $UserOid = $null
                        $UserDisplay = $null
                        $GuidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

                        # Add/Edit user tasks nest the full target user in a UserObj parameter.
                        # The UPN is either stored directly or composed from username + domain
                        # (matching how New-CIPPUser/Set-CIPPUser build it).
                        $UserObj = $TaskParameters.UserObj
                        if ($UserObj) {
                            if ($UserObj.userPrincipalName -is [string] -and $UserObj.userPrincipalName -match '@') {
                                $UserUpn = $UserObj.userPrincipalName
                            } elseif ($UserObj.username -is [string] -and -not [string]::IsNullOrWhiteSpace($UserObj.username)) {
                                $UserDomain = if ($UserObj.Domain -is [string] -and $UserObj.Domain) { $UserObj.Domain } else { $UserObj.primDomain.value }
                                if ($UserDomain -is [string] -and -not [string]::IsNullOrWhiteSpace($UserDomain)) { $UserUpn = "$($UserObj.username)@$UserDomain" }
                            }
                            if ($UserObj.id -is [string] -and $UserObj.id -match $GuidPattern) { $UserOid = $UserObj.id }
                            if ($UserObj.displayName -is [string] -and -not [string]::IsNullOrWhiteSpace($UserObj.displayName)) { $UserDisplay = $UserObj.displayName }
                        }

                        if (-not $UserUpn -and -not $UserOid) {
                            $ParamKeys = @('UserPrincipalName', 'UPN', 'username', 'user', 'userid', 'id')
                            foreach ($ParamKey in $ParamKeys) {
                                $ParamValue = $TaskParameters.$ParamKey
                                # Form fields store autocomplete selections as {label, value} objects.
                                if ($ParamValue -isnot [string] -and $null -ne $ParamValue.value -and $ParamValue.value -is [string]) { $ParamValue = $ParamValue.value }
                                if ($ParamValue -isnot [string] -or [string]::IsNullOrWhiteSpace($ParamValue) -or $ParamValue -match '%') { continue }
                                if (-not $UserUpn -and $ParamValue -match '@') { $UserUpn = $ParamValue }
                                elseif (-not $UserOid -and $ParamValue -match $GuidPattern) { $UserOid = $ParamValue }
                            }
                        }

                        if ($UserUpn -or $UserOid) {
                            $TaskAffectedUser = [pscustomobject]@{
                                UPN         = $UserUpn
                                AzureOID    = $UserOid
                                DisplayName = $UserDisplay
                            }
                        }

                        # Device-targeted tasks carry the Intune managed device id (GUID/DeviceId, or
                        # DeviceFilter on New-CIPPDeviceAction) or the Entra device id (Device on the LAPS
                        # and recovery key commands), sometimes with a serial or name.
                        $DeviceIntuneId = $null
                        $DeviceEntraId = $null
                        foreach ($DeviceKey in @('GUID', 'DeviceId', 'ManagedDeviceId', 'DeviceID', 'DeviceFilter', 'Device')) {
                            $DeviceValue = $TaskParameters.$DeviceKey
                            if ($DeviceValue -isnot [string] -and $null -ne $DeviceValue.value -and $DeviceValue.value -is [string]) { $DeviceValue = $DeviceValue.value }
                            if ($DeviceValue -is [string] -and $DeviceValue -match $GuidPattern) {
                                if ($DeviceKey -eq 'Device') { $DeviceEntraId = $DeviceValue } else { $DeviceIntuneId = $DeviceValue }
                                break
                            }
                        }
                        $DeviceSerial = @('SerialNumber', 'serialNumber') | ForEach-Object { $TaskParameters.$_ } | Where-Object { $_ -is [string] -and -not [string]::IsNullOrWhiteSpace($_) -and $_ -notmatch '%' } | Select-Object -First 1
                        $DeviceName = @('DeviceName', 'deviceName') | ForEach-Object { $TaskParameters.$_ } | Where-Object { $_ -is [string] -and -not [string]::IsNullOrWhiteSpace($_) -and $_ -notmatch '%' } | Select-Object -First 1
                        if ($DeviceIntuneId -or $DeviceEntraId -or $DeviceSerial) {
                            $TaskAffectedDevice = [pscustomobject]@{
                                IntuneId      = $DeviceIntuneId
                                EntraDeviceId = $DeviceEntraId
                                SerialNumber  = $DeviceSerial
                                DisplayName   = $DeviceName
                            }
                        }

                        # Per-task PsaTicketStrategy (configured on the task) overrides the global
                        # HaloPSA.LinkTicketsToUsers toggle. Lets MSPs decide on a per-task basis
                        # whether a wide result set (e.g. "users without MFA") should produce one
                        # ticket per user or one consolidated ticket per tenant.
                        $TaskStrategy = $TaskInfo.PsaTicketStrategy
                        $ShouldSplit = switch ($TaskStrategy) {
                            'split' { $true }
                            'consolidated' { $false }
                            default { [bool]($HaloConfig.LinkTicketsToUsers -or $NinjaConfig.LinkTicketsToUsers) }
                        }

                        if ($ShouldSplit -and $Results -is [array] -and $Results.Count -gt 0 -and $Results[0] -isnot [string]) {
                            $UpnFieldCandidates = @('UserPrincipalName', 'userPrincipalName', 'UPN', 'userId', 'Userkey', 'Member')
                            $RowProperties = $Results[0].PSObject.Properties.Name
                            $UpnField = $UpnFieldCandidates | Where-Object { $_ -in $RowProperties } | Select-Object -First 1

                            if ($UpnField) {
                                $DisplayFieldCandidates = @('DisplayName', 'displayName', 'userDisplayName')
                                $DisplayField = $DisplayFieldCandidates | Where-Object { $_ -in $RowProperties } | Select-Object -First 1

                                $Groups = $Results | Group-Object -Property $UpnField

                                foreach ($Group in $Groups) {
                                    $GroupKey = $Group.Name
                                    $GroupHTMLFragment = $Group.Group | ForEach-Object { ConvertTo-AlertDisplayRow -Row $_ } | ConvertTo-Html -Fragment
                                    # This path rebuilds the body from the grouped rows instead of using
                                    # $HTML, so everything appended to $HTML after the table - the snooze
                                    # buttons and the alert comment
                                    $GroupTable = $GroupHTMLFragment -replace '\[\[BR\]\]', '<br />' -replace '<table>', "$AlertHeader $TableDesign<table class=adaptiveTable>" | Out-String
                                    $GroupSnooze = Get-AlertSnoozeLinksHtml -Rows $Group.Group -CIPPURL $SnoozeCIPPURL -CmdletName $TaskInfo.Command -Tenant $TenantFilter
                                    $GroupHTML = ConvertTo-PSAHtml -Html (-join ($GroupTable, $GroupSnooze, $AlertCommentHtml))

                                    if ([string]::IsNullOrWhiteSpace($GroupKey)) {
                                        # Rows without a usable user identifier - fall back to the
                                        # task-level affected user if one was resolved.
                                        $GroupParams = @{ Type = 'psa'; Title = $title; HTMLContent = $GroupHTML; TenantFilter = $TenantFilter; PSAReference = $PsaReference; PSATicketId = $PsaTicketId; PSAConsolidationKey = $PsaConsolidationKey }
                                        if ($TaskAffectedUser) { $GroupParams.AffectedUser = $TaskAffectedUser }
                                        if ($TaskAffectedDevice) { $GroupParams.AffectedDevice = $TaskAffectedDevice }
                                        if ($TaskPsaPriority) { $GroupParams.PsaTicketPriority = $TaskPsaPriority; $GroupParams.PsaPriorityEscalated = [bool]$EscalatedPsaPriority }
                                        if ($Severity) { $GroupParams.Severity = $Severity }
                                        $Outcomes.Add([pscustomobject]@{ Channel = 'PSA'; Result = [string]((Send-CIPPAlert @GroupParams) -join ' ') })
                                    } else {
                                        $GroupDisplayName = if ($DisplayField) { $Group.Group[0].$DisplayField } else { $null }
                                        $UserLabel = if ($GroupDisplayName) { "$GroupDisplayName ($GroupKey)" } else { $GroupKey }
                                        $UserTitle = "$title - $UserLabel"
                                        $AffectedUser = [pscustomobject]@{
                                            UPN         = $GroupKey
                                            DisplayName = $GroupDisplayName
                                        }
                                        $UserParams = @{ Type = 'psa'; Title = $UserTitle; HTMLContent = $GroupHTML; TenantFilter = $TenantFilter; AffectedUser = $AffectedUser; PSAReference = $PsaReference; PSATicketId = $PsaTicketId; PSAConsolidationKey = $(if ($PsaConsolidationKey) { "$PsaConsolidationKey|$GroupKey" }) }
                                        if ($TaskPsaPriority) { $UserParams.PsaTicketPriority = $TaskPsaPriority; $UserParams.PsaPriorityEscalated = [bool]$EscalatedPsaPriority }
                                        if ($Severity) { $UserParams.Severity = $Severity }
                                        if ($TaskAffectedDevice) { $UserParams.AffectedDevice = $TaskAffectedDevice }
                                        $Outcomes.Add([pscustomobject]@{ Channel = 'PSA'; Result = [string]((Send-CIPPAlert @UserParams) -join ' ') })
                                    }
                                }
                                $PsaSplitSent = $true
                            }
                        }
                    }
                } catch {
                    Write-Information "Failed to resolve PSA affected user or split by user, falling back to consolidated ticket: $($_.Exception.Message)"
                }

                if (-not $PsaSplitSent) {
                    $PsaParams = @{ Type = 'psa'; Title = $title; HTMLContent = (ConvertTo-PSAHtml -Html $HTML); TenantFilter = $TenantFilter; PSAReference = $PsaReference; PSATicketId = $PsaTicketId; PSAConsolidationKey = $PsaConsolidationKey }
                    if ($TaskAffectedUser) { $PsaParams.AffectedUser = $TaskAffectedUser }
                    if ($TaskAffectedDevice) { $PsaParams.AffectedDevice = $TaskAffectedDevice }
                    if ($TaskPsaPriority) { $PsaParams.PsaTicketPriority = $TaskPsaPriority; $PsaParams.PsaPriorityEscalated = [bool]$EscalatedPsaPriority }
                    if ($Severity) { $PsaParams.Severity = $Severity }
                    $Outcomes.Add([pscustomobject]@{ Channel = 'PSA'; Result = [string]((Send-CIPPAlert @PsaParams) -join ' ') })
                }
            }
            '*push*' {
                # Only the CIPP operator who created the task gets the push; there is no tenant-wide push
                # channel and the affected M365 user is never the target. Devices are keyed on the decoded
                # principal's userDetails (see Invoke-ExecPushSubscription), so resolve the same value here
                # rather than trusting the separate -name header, which is the app id for API clients.
                $PushTarget = $ExecutingUser
                try {
                    $Principal = $TaskParameters.Headers.'x-ms-client-principal'
                    if ($Principal) {
                        $Decoded = ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Principal)) | ConvertFrom-Json).userDetails
                        if ($Decoded) { $PushTarget = $Decoded }
                    }
                } catch { Write-Information "Could not decode the task principal for push: $($_.Exception.Message)" }
                $PushCount = if ($Results -is [array]) { $Results.Count } else { 1 }
                $TaskUrl = if ($TaskInfo.RowKey) { "/cipp/scheduler/task?id=$($TaskInfo.RowKey)" } else { '/cipp/scheduler' }
                $Outcomes.Add([pscustomobject]@{ Channel = 'Push'; Result = [string]((Send-CIPPAlert -Type 'push' -TargetUser $PushTarget -Title $title -PushMessage "$TaskType finished for $TenantFilter with $PushCount result(s)" -Url $TaskUrl -APIName 'Scheduled Task Alerts') -join ' ') })
            }
            '*email*' {
                # Deliberately untouched by PsaTicketId: that field drives the PSA note only. What a
                # mail-ingesting PSA threads on is whatever the operator put in Reference, which is
                # already carried into the title above - stamping a ticket token onto every subject
                # would push CIPP's own convention onto recipients who never asked for it.
                $EmailParams = @{
                    Type         = 'email'
                    Title        = $title
                    HTMLContent  = $HTML
                    TenantFilter = $TenantFilter
                }
                if ($TaskAttachments) {
                    $EmailParams.Attachments = $TaskAttachments
                }
                $Outcomes.Add([pscustomobject]@{ Channel = 'Email'; Result = [string]((Send-CIPPAlert @EmailParams) -join ' ') })
            }
            '*webhook*' {
                # Build per-item snooze metadata for alert tasks
                $SnoozeInfo = $null
                if ($TaskType -eq 'Alert' -and $Results -is [array] -and $Results.Count -gt 0 -and $Results[0] -isnot [string]) {
                    try {
                        $SnoozeInfo = [PSCustomObject]@{
                            apiEndpoint = '/api/ExecSnoozeAlert'
                            cmdletName  = $TaskInfo.Command
                            tenant      = $TenantFilter
                            durations   = @(7, 14, 30, 90)
                            items       = @($Results | ForEach-Object {
                                    $HashResult = Get-AlertContentHash -AlertItem $_
                                    [PSCustomObject]@{
                                        contentHash    = $HashResult.ContentHash
                                        contentPreview = $HashResult.ContentPreview
                                        alertItem      = $_
                                    }
                                })
                        }
                    } catch {
                        Write-Information "Failed to generate snooze metadata for webhook: $($_.Exception.Message)"
                    }
                }

                $Webhook = if ($UseStandardizedSchema) {
                    $obj = [PSCustomObject]@{
                        tenantId      = $TenantInfo.customerId
                        tenant        = $TenantFilter
                        taskType      = $TaskType
                        executingUser = $ExecutingUser
                        task          = [PSCustomObject]@{
                            id        = $TaskInfo.RowKey
                            name      = $TaskInfo.Name
                            command   = $TaskInfo.Command
                            state     = $TaskInfo.TaskState
                            reference = $TaskInfo.Reference
                            scheduled = $TaskInfo.ScheduledTime
                            executed  = $TaskInfo.ExecutedTime
                            partition = $TaskInfo.PartitionKey
                        }
                        results       = $Results
                        alertComment  = $TaskInfo.AlertComment
                    }
                    if ($Severity) { $obj | Add-Member -NotePropertyName 'severity' -NotePropertyValue $Severity }
                    if ($Occurrences) { $obj | Add-Member -NotePropertyMembers @{ configuredSeverity = [string]$TaskInfo.Severity; occurrences = $Occurrences } }
                    if ($SnoozeInfo) { $obj | Add-Member -NotePropertyName 'snooze' -NotePropertyValue $SnoozeInfo }
                    $obj
                } else {
                    $obj = [PSCustomObject]@{
                        tenantId     = $TenantInfo.customerId
                        Tenant       = $TenantFilter
                        TaskInfo     = $TaskInfo
                        Results      = $Results
                        AlertComment = $TaskInfo.AlertComment
                    }
                    if ($Occurrences) { $obj | Add-Member -NotePropertyMembers @{ Severity = $Severity; Occurrences = $Occurrences } }
                    if ($SnoozeInfo) { $obj | Add-Member -NotePropertyName 'Snooze' -NotePropertyValue $SnoozeInfo }
                    $obj
                }
                $Outcomes.Add([pscustomobject]@{ Channel = 'Webhook'; Result = [string]((Send-CIPPAlert -Type 'webhook' -Title $title -TenantFilter $TenantFilter -JSONContent $($Webhook | ConvertTo-Json -Depth 20) -APIName 'Scheduled Task Alerts' -SchemaSource $TaskType -InvokingCommand $TaskInfo.Command -UseStandardizedSchema:$UseStandardizedSchema) -join ' ') })
            }
        }

        Write-Information "Successfully sent alerts for task $($TaskInfo.Name)"

    } catch {
        Write-Warning "Failed to send scheduled task alerts: $($_.Exception.Message)"
        Write-LogMessage -API 'Scheduler_Alerts' -tenant $TenantFilter -message "Failed to send alerts for task $($TaskInfo.Name): $($_.Exception.Message)" -sev Error
        $Outcomes.Add([pscustomobject]@{ Channel = 'All'; Result = "Error: $($_.Exception.Message)" })
    }
    return @($Outcomes)
}
