function New-HaloPSATicket {
  [CmdletBinding(SupportsShouldProcess)]
  param (
    $title,
    $description,
    $client,
    [string]$UserUPN,
    [string]$AzureOID,
    [string]$DisplayName,
    # Per-alert priority override. Left untyped so callers can hand over either a raw Halo
    # priority id or the {label, value} shape the alert form stores, matching how the
    # integration-wide DefaultPriority is read below.
    $TicketPriority,
    # TicketPriority comes from an escalation step, so an open ticket the alert is added to takes it too.
    [switch]$RaisePriority,
    [int]$TicketId,
    [string]$ConsolidationKey
  )
  #Get HaloPSA Token based on the config we have.
  $Table = Get-CIPPTable -TableName Extensionsconfig
  $Configuration = ((Get-CIPPAzDataTableEntity @Table).config | ConvertFrom-Json).HaloPSA
  $TicketTable = Get-CIPPTable -TableName 'PSATickets'
  $token = Get-HaloToken -configuration $Configuration
  $UserAgent = Get-CippUserAgent

  # Resolve affected user to a HaloPSA contact when the integration is configured for it.
  # Unmatched users fall through to userlookup.id = -1 (the client's General User contact).
  # An explicit TicketId means the caller already knows which ticket the work belongs to, so there
  # is nothing to resolve - the target ticket carries its own user. This is the case that matters
  # for onboarding: a user created seconds ago is never a HaloPSA contact yet, so matching would
  # always miss and stamp the ticket with the General User fallback.
  $MatchedUser = $null
  $UserLinkActive = $TicketId -le 0 -and $Configuration.LinkTicketsToUsers -and ($UserUPN -or $AzureOID)
  if ($UserLinkActive) {
    $MatchedUser = Get-HaloUser -AzureOID $AzureOID -Email $UserUPN -ClientId $client -Configuration $Configuration -Token $token
    if (-not $MatchedUser) {
      $UnmatchedLabel = if ($DisplayName) { "$DisplayName ($UserUPN)" } else { $UserUPN }
      Write-LogMessage -API 'HaloPSATicket' -message "No HaloPSA contact match for $UserUPN in client $client - falling back to General User" -sev Warning
      $description = "$description<p><em>Affected user: $UnmatchedLabel - no matching HaloPSA contact found, ticket assigned to General User.</em></p>"
    }
  }
  # A caller may provide a stable consolidation key when the visible title contains
  # dynamic data such as a timestamp. Without one, retain the existing title behavior.
  $HashBase = if ([string]::IsNullOrWhiteSpace($ConsolidationKey)) {
    $title
  } else {
    $ConsolidationKey
  }

  # Preserve the existing per-user separation when LinkTicketsToUsers is enabled.
  $HashInput = if ($UserLinkActive -and $UserUPN) {
    "$HashBase|$UserUPN"
  } else {
    $HashBase
  }

  $TitleHash = Get-StringHash -String $HashInput

  # Halo requires a site_id whenever a specific user is set on the ticket; pull it from the
  # matched user record. When no user is matched, leave site_id null and let Halo resolve it
  # from the General User (id = -1).
  $SiteId = if ($MatchedUser) { $MatchedUser.site_id } else { $null }

  # A caller-supplied TicketId targets a ticket CIPP did not open - a scheduled task carrying a PSA
  # reference back to the request it came from - so it bypasses the consolidation table entirely.
  # Otherwise fall back to the ticket CIPP opened for this title, when consolidation is enabled.
  $TargetTicketId = $null
  $LegacyTicket = $null
  if ($TicketId -gt 0) {
    $TargetTicketId = $TicketId
    Write-Information "Targeting caller-supplied HaloPSA ticket: $TargetTicketId"
  } elseif ($Configuration.ConsolidateTickets) {
    $ExistingTicket = Get-CIPPAzDataTableEntity @TicketTable -Filter "PartitionKey eq 'HaloPSA' and RowKey eq '$($client)-$($TitleHash)'"
    # Tickets opened before a stable key was supplied are stored under the title hash; adopt them
    # once so a wording change in the title does not fork the open ticket.
    if (-not $ExistingTicket -and -not [string]::IsNullOrWhiteSpace($ConsolidationKey)) {
      $LegacyHashInput = if ($UserLinkActive -and $UserUPN) { "$title|$UserUPN" } else { $title }
      $LegacyTicket = Get-CIPPAzDataTableEntity @TicketTable -Filter "PartitionKey eq 'HaloPSA' and RowKey eq '$($client)-$(Get-StringHash -String $LegacyHashInput)'"
      $ExistingTicket = $LegacyTicket
    }
    if ($ExistingTicket) {
      Write-Information "Ticket already exists in HaloPSA: $($ExistingTicket.TicketID)"
      $TargetTicketId = $ExistingTicket.TicketID
    }
  }

  if ($TargetTicketId) {
    $LookupError = $null
    $Ticket = try {
      Invoke-RestMethod -UserAgent $UserAgent -Uri "$($Configuration.ResourceURL)/Tickets/$($TargetTicketId)?includedetails=true&includelastaction=false&nocache=undefined&includeusersassets=false&isdetailscreen=true" -ContentType 'application/json; charset=utf-8' -Method Get -Headers @{Authorization = "Bearer $($token.access_token)" }
    }
    catch {
      $LookupError = (@($_.Exception.Message, $_.ErrorDetails.Message) | Where-Object { $_ }) -join ' '
    }
    if ($Ticket.id) {
      if (!$Ticket.hasbeenclosed) {
        Write-Information 'Ticket is still open, adding new note'
        if ($LegacyTicket -and $PSCmdlet.ShouldProcess('HaloPSA consolidation row', 'Re-key')) {
          try {
            $RekeyedTicket = [PSCustomObject]@{
              PartitionKey = 'HaloPSA'
              RowKey       = "$($client)-$($TitleHash)"
              Title        = $LegacyTicket.Title
              ClientId     = $LegacyTicket.ClientId
              TicketID     = $LegacyTicket.TicketID
              ConsolidationKey = [string]$ConsolidationKey
            }
            Add-CIPPAzDataTableEntity @TicketTable -Entity $RekeyedTicket -Force
            Remove-CIPPAzDataTableEntity @TicketTable -Entity $LegacyTicket -Force
            Write-Information "Moved consolidation row for ticket $TargetTicketId to its stable key"
          }
          catch {
            Write-Information "Failed to re-key consolidation row for ticket $($TargetTicketId): $($_.Exception.Message)"
          }
        }
        # Halo won't take a note without an outcome - it answers "An Outcome must be entered
        # for this Action" - so fall back to 7, the built-in Internal Note outcome, when the
        # integration hasn't been given one. The failure this used to hit was the API user not
        # having rights to the action, which is caught below and falls back to a new ticket so
        # the alert still lands somewhere.
        $Outcome = if ($Configuration.Outcome) {
          $Configuration.Outcome.value ?? $Configuration.Outcome
        } else {
          7
        }
        $Object = [PSCustomObject]@{
          ticket_id      = $TargetTicketId
          outcome_id     = $Outcome
          hiddenfromuser = $true
          note_html      = $description
        }

        $body = ConvertTo-Json -Compress -Depth 10 -InputObject @($Object)
        $NoteAdded = $false
        try {
          if ($PSCmdlet.ShouldProcess('Add note to HaloPSA ticket', 'Add note')) {
            $Action = Invoke-RestMethod -UserAgent $UserAgent -Uri "$($Configuration.ResourceURL)/actions" -ContentType 'application/json; charset=utf-8' -Method Post -Body $body -Headers @{Authorization = "Bearer $($token.access_token)" }
            Write-Information "Note added to ticket in HaloPSA: $TargetTicketId"
            $NoteAdded = $true
          }
        }
        catch {
          $Message = if ($_.ErrorDetails.Message) {
            Get-NormalizedError -Message $_.ErrorDetails.Message
          }
          else {
            $_.Exception.message
          }
          # Don't return here - if appending a note failed (e.g. permissions on the action,
          # invalid outcome_id) we still want to create a fresh ticket so the alert isn't lost.
          $OutcomeHint = if ($Configuration.Outcome) {
            "Outcome $Outcome is set for this integration - check the HaloPSA API user can run that action."
          } else {
            "No Outcome is configured, so the built-in Internal Note action ($Outcome) was used. If it has been removed or the API user cannot run it, pick a different Outcome on the HaloPSA integration page."
          }
          Write-LogMessage -message "Failed to add note to HaloPSA ticket $($TargetTicketId): $Message - falling back to creating a new ticket. $OutcomeHint" -API 'HaloPSATicket' -sev Warning -LogData (Get-CippException -Exception $_)
          Write-Information "Failed to add note to HaloPSA ticket: $Message; creating a new ticket instead"
          Write-Information "Body we tried to ship: $body"
        }

        $EscalatedPriority = ($TicketPriority.value ?? $TicketPriority) -as [int]
        if ($NoteAdded -and $RaisePriority -and $EscalatedPriority -gt 0 -and $Ticket.priority_id -ne $EscalatedPriority -and $PSCmdlet.ShouldProcess("HaloPSA ticket $TargetTicketId", 'Set priority')) {
          try {
            $PriorityBody = ConvertTo-Json -Compress -InputObject @(@{ id = [int]$TargetTicketId; priority_id = $EscalatedPriority })
            $null = Invoke-RestMethod -UserAgent $UserAgent -Uri "$($Configuration.ResourceURL)/Tickets" -ContentType 'application/json; charset=utf-8' -Method Post -Body $PriorityBody -Headers @{Authorization = "Bearer $($token.access_token)" }
            Write-Information "Priority of HaloPSA ticket $TargetTicketId set to $EscalatedPriority"
          }
          catch {
            Write-LogMessage -message "Failed to set the priority of HaloPSA ticket $($TargetTicketId): $($_.Exception.Message)" -API 'HaloPSATicket' -sev Warning -LogData (Get-CippException -Exception $_)
          }
        }

        if ($NoteAdded) {
          return "Note added to ticket in HaloPSA: $TargetTicketId"
        }
      }
      else {
        # Falling through to a new ticket keeps the result from being lost, but silently doing so
        # reads as CIPP ignoring the reference, so say which ticket was skipped and why.
        Write-LogMessage -message "HaloPSA ticket $TargetTicketId is closed - the update was raised as a new ticket instead." -API 'HaloPSATicket' -sev Warning
      }
    }
    else {
      Write-Information 'Existing ticket could not be found. Creating a new ticket instead.'
      if ($TicketId -gt 0) {
        # Halo reads the ticket as the API application's login agent, so a ticket outside that agent's
        # teams, ticket types or clients looks the same as one that does not exist.
        $Detail = if ($LookupError) { " ($LookupError)" } else { '' }
        Write-LogMessage -message "HaloPSA ticket $TargetTicketId could not be found$Detail - the update was raised as a new ticket instead. Check the ticket number, and that the agent the HaloPSA API application logs in as has 'Can view Tickets that are assigned to other Agents' and 'Can Edit Tickets Which Are Not Assigned To Them'." -API 'HaloPSATicket' -sev Warning
      }
    }
  }

  $UserLookupId = if ($MatchedUser) { $MatchedUser.id } else { -1 }
  $UserLookupDisplay = if ($MatchedUser) {
    if ($DisplayName) { $DisplayName } else { $UserUPN }
  } else {
    'Enter Details Manually'
  }
  $UserNameValue = if ($MatchedUser) {
    if ($DisplayName) { $DisplayName } else { $UserUPN }
  } else {
    $null
  }

  $Object = [PSCustomObject]@{
    files                      = $null
    usertype                   = 1
    userlookup                 = @{
      id            = $UserLookupId
      lookupdisplay = $UserLookupDisplay
    }
    client_id                  = [int]($client | Select-Object -Last 1)
    _forcereassign             = $true
    site_id                    = $SiteId
    user_name                  = $UserNameValue
    reportedby                 = $null
    summary                    = $title
    details_html               = $description
    donotapplytemplateintheapi = $true
    attachments                = @()
    _novalidate                = $true
  }

  if ($Configuration.TicketType) {
    $TicketType = $Configuration.TicketType.value ?? $Configuration.TicketType
    $object | Add-Member -MemberType NoteProperty -Name 'tickettype_id' -Value $TicketType -Force
  }
  # Priority sources in precedence order: the per-alert override configured on the alert, then the
  # integration-wide default. Both can be stored as a {label, value} autocomplete object or as a
  # raw id depending on where they were saved, so unwrap .value first. A value that isn't a usable
  # Halo priority id falls through to the next source rather than failing the ticket - Halo applies
  # the SLA default when priority_id is absent.
  #
  # This only runs on the create path. The note path above (a caller-supplied TicketId or a
  # ConsolidateTickets match) returns before here, so appending a note to an existing ticket
  # leaves its priority alone unless RaisePriority is set - the same way tickettype_id is not re-applied.
  $PrioritySources = @(
    @{ Label = 'alert'; Value = ($TicketPriority.value ?? $TicketPriority) }
    @{ Label = 'HaloPSA.DefaultPriority'; Value = ($Configuration.DefaultPriority.value ?? $Configuration.DefaultPriority) }
  )
  $ResolvedPriority = $null
  $PrioritySource = $null
  foreach ($Source in $PrioritySources) {
    if ([string]::IsNullOrWhiteSpace([string]$Source.Value)) { continue }
    $PriorityInt = $Source.Value -as [int]
    if ($PriorityInt -and $PriorityInt -gt 0) {
      $ResolvedPriority = $PriorityInt
      $PrioritySource = $Source.Label
      break
    }
    # Value isn't a valid Halo priority id (legacy data, hint-row selection, etc.). Skip it rather
    # than crashing the cast and try the next source.
    Write-LogMessage -message "HaloPSA priority value '$($Source.Value)' from $($Source.Label) is not a valid priority id - falling back" -API 'HaloPSATicket' -sev Warning
  }

  # A priority id only means something within an SLA - the same id maps to a different priority
  # under a different SLA. When the ticket type has no SLA there is nothing for it to resolve
  # against, so send no priority and let Halo apply its own rather than gambling on whichever SLA
  # it happens to pick. This is the same test Get-HaloPriority uses to decide it has nothing to
  # offer, so a priority can never be sent that the settings page would not have let you choose.
  # Only checked when there is a priority to send, so the common path costs no extra API call.
  if ($ResolvedPriority) {
    if (Get-HaloTicketTypeSlaId -TicketType ($Configuration.TicketType.value ?? $Configuration.TicketType) -Configuration $Configuration -Token $token) {
      $object | Add-Member -MemberType NoteProperty -Name 'priority_id' -Value $ResolvedPriority -Force
    } else {
      Write-Information "Ticket type has no SLA attached - omitting priority_id ($ResolvedPriority from $PrioritySource) so HaloPSA applies its own priority"
    }
  }
  # Halo records tickets created over the API as 'Manual' unless the payload carries a source, so
  # MSPs who want CIPP's tickets identifiable create their own source in Halo and select it here.
  # Blank keeps the previous behaviour exactly - no source is sent and Halo applies its default.
  $RequestSource = $Configuration.RequestSource.value ?? $Configuration.RequestSource
  if ($null -ne $RequestSource -and "$RequestSource".Trim() -ne '') {
    # Halo source ids include 0 (Email) and negatives (built-in integrations, e.g. -9 Ninja RMM),
    # so presence has to be tested before parsing. The '-gt 0' guard the priority block uses would
    # drop both, and '-as [int]' can't be the guard either - it turns $null and '' into 0, which
    # would silently stamp Email on every install that left this blank.
    $SourceInt = 0
    if ([int]::TryParse("$RequestSource", [ref]$SourceInt)) {
      $object | Add-Member -MemberType NoteProperty -Name 'source' -Value $SourceInt -Force
    } else {
      Write-LogMessage -message "HaloPSA.RequestSource value '$RequestSource' is not a valid integer - omitting source from ticket payload" -API 'HaloPSATicket' -sev Warning
    }
  }
  #use the token to create a new ticket in HaloPSA
  $body = ConvertTo-Json -Compress -Depth 10 -InputObject @($Object)

  Write-Information 'Sending ticket to HaloPSA'
  Write-Information $body
  try {
    if ($PSCmdlet.ShouldProcess('Send ticket to HaloPSA', 'Create ticket')) {
      $Ticket = Invoke-RestMethod -UserAgent $UserAgent -Uri "$($Configuration.ResourceURL)/Tickets" -ContentType 'application/json; charset=utf-8' -Method Post -Body $body -Headers @{Authorization = "Bearer $($token.access_token)" }
      Write-Information "Ticket created in HaloPSA: $($Ticket.id)"

      if ($Configuration.ConsolidateTickets) {
        $TicketObject = [PSCustomObject]@{
          PartitionKey = 'HaloPSA'
          RowKey       = "$($client)-$($TitleHash)"
          Title        = $title
          ClientId     = $client
          TicketID     = $Ticket.id
          ConsolidationKey = [string]$ConsolidationKey
        }
        Add-CIPPAzDataTableEntity @TicketTable -Entity $TicketObject -Force
        Write-Information 'Ticket added to consolidation table'
      }
      return "Ticket created in HaloPSA: $($Ticket.id)"
    }
  }
  catch {
    $Message = if ($_.ErrorDetails.Message) {
      Get-NormalizedError -Message $_.ErrorDetails.Message
    }
    else {
      $_.Exception.message
    }
    Write-LogMessage -message "Failed to send ticket to HaloPSA: $Message" -API 'HaloPSATicket' -sev Error -LogData (Get-CippException -Exception $_)
    Write-Information "Failed to send ticket to HaloPSA: $Message"
    Write-Information "Body we tried to ship: $body"
    return "Failed to send ticket to HaloPSA: $Message"
  }
}
