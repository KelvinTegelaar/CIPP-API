function Invoke-EditCrossTenantAccess {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Administration.ReadWrite
    .DESCRIPTION
        Updates a tenant's default cross-tenant access settings, or adds or updates a partner organisation. 
        Leave partnerTenantId empty to edit the default settings. Settings left out, or set to 'unchanged', are not touched.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Body.tenantFilter
    # Partner organisation tenant ID or one of its domains. Empty edits the default settings.
    $Partner = "$($Request.Body.partnerTenantId)".Trim()

    $Requested = [ordered]@{
        # allowed or blocked for all users and applications, inherit (partners only) to use the default settings, or unchanged
        b2bCollaborationInbound             = $Request.Body.b2bCollaborationInbound
        b2bCollaborationOutbound            = $Request.Body.b2bCollaborationOutbound
        b2bDirectConnectInbound             = $Request.Body.b2bDirectConnectInbound
        b2bDirectConnectOutbound            = $Request.Body.b2bDirectConnectOutbound
        m365CollaborationInbound            = $Request.Body.m365CollaborationInbound
        m365CollaborationOutbound           = $Request.Body.m365CollaborationOutbound
        # Free/Busy level: basic (time only) or limitedDetails (time, subject and location); blocked, inherit or unchanged
        freeBusy                            = $Request.Body.freeBusy
        # MailTips level: limited or all; blocked, inherit or unchanged
        mailTips                            = $Request.Body.mailTips
        # Calendar sharing level: simple (time only), detail (time, subject and location) or reviewer (full details); blocked, inherit or unchanged
        calendarSharing                     = $Request.Body.calendarSharing
        # Anonymous calendar publishing level (default settings only): simple, detail or reviewer; blocked, inherit or unchanged
        anonymousCalendarSharing            = $Request.Body.anonymousCalendarSharing
        # Individual Microsoft 365 capabilities: allowed or blocked for all resources, inherit removes the override
        crossTenantCalendarAvailabilityBasic          = $Request.Body.crossTenantCalendarAvailabilityBasic
        crossTenantCalendarAvailabilityLimitedDetails = $Request.Body.crossTenantCalendarAvailabilityLimitedDetails
        crossTenantMailTipsLimited                    = $Request.Body.crossTenantMailTipsLimited
        crossTenantMailTipsAll                        = $Request.Body.crossTenantMailTipsAll
        crossTenantCalendarSharingFreeBusySimple      = $Request.Body.crossTenantCalendarSharingFreeBusySimple
        crossTenantCalendarSharingFreeBusyDetail      = $Request.Body.crossTenantCalendarSharingFreeBusyDetail
        crossTenantCalendarSharingFreeBusyReviewer    = $Request.Body.crossTenantCalendarSharingFreeBusyReviewer
        anonymousCalendarSharingFreeBusySimple        = $Request.Body.anonymousCalendarSharingFreeBusySimple
        anonymousCalendarSharingFreeBusyDetail        = $Request.Body.anonymousCalendarSharingFreeBusyDetail
        anonymousCalendarSharingFreeBusyReviewer      = $Request.Body.anonymousCalendarSharingFreeBusyReviewer
        # inherit (partners only) clears the partner's own trust settings
        inboundTrust                        = $Request.Body.inboundTrust
        # Accept MFA, compliant devices and hybrid-joined devices from the other tenant
        isMfaAccepted                       = $Request.Body.isMfaAccepted
        isCompliantDeviceAccepted           = $Request.Body.isCompliantDeviceAccepted
        isHybridAzureADJoinedDeviceAccepted = $Request.Body.isHybridAzureADJoinedDeviceAccepted
        # Automatically redeem invitations (partners only)
        inboundAllowed                      = $Request.Body.inboundAllowed
        outboundAllowed                     = $Request.Body.outboundAllowed
    }
    $Settings = @{}
    foreach ($Key in $Requested.Keys) {
        $Value = $Requested[$Key]
        if ($null -ne $Value -and "$Value" -notin '', 'unchanged') { $Settings[$Key] = $Value }
    }
    if ("$($Settings['inboundTrust'])" -eq 'inherit') {
        foreach ($Flag in 'isMfaAccepted', 'isCompliantDeviceAccepted', 'isHybridAzureADJoinedDeviceAccepted') { $Settings.Remove($Flag) }
    } else {
        $Settings.Remove('inboundTrust')
    }

    try {
        $PartnerTenantId = $Partner
        $ParsedId = [guid]::Empty
        if ($Partner -and -not [guid]::TryParse($Partner, [ref]$ParsedId)) {
            $Lookup = try {
                New-GraphGetRequest -uri "https://graph.microsoft.com/v1.0/tenantRelationships/findTenantInformationByDomainName(domainName='$([uri]::EscapeDataString($Partner))')" -tenantid $env:TenantID -NoAuthCheck $true -AsApp $true
            } catch { $null }
            if (-not $Lookup.tenantId) { throw [System.ArgumentException]::new("No Microsoft 365 tenant found for '$Partner'.") }
            $PartnerTenantId = $Lookup.tenantId
        }
        $Result = Set-CIPPCrossTenantAccess -TenantFilter $TenantFilter -PartnerTenantId $PartnerTenantId -Settings $Settings
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $Result = "Failed to update cross-tenant access settings: $ErrorMessage. Some changes may already have been applied."
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Error
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
