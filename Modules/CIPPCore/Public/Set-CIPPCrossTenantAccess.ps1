function Set-CIPPCrossTenantAccess {
    <#
    .SYNOPSIS
        Updates the default cross-tenant access policy, or creates or updates a partner organisation
    .DESCRIPTION
        Settings holds only what changes:
        - b2bCollaborationInbound/Outbound, b2bDirectConnectInbound/Outbound: allowed or blocked (all
          users and all applications), or inherit (partners only) to fall back to the default policy.
        - isMfaAccepted, isCompliantDeviceAccepted, isHybridAzureADJoinedDeviceAccepted: inbound trust.
          Graph replaces the whole inboundTrust object, so unset flags keep their current value; a
          partner without its own trust starts from the default policy's. inboundTrust = inherit
          (partners only) clears the partner's trust instead.
        - inboundAllowed, outboundAllowed: automatic invitation redemption (partners only).
        - m365CollaborationInbound/Outbound: Microsoft 365 collaboration trust for all users.
        - Microsoft 365 capability names: allowed or blocked for all users, or inherit to
          remove the explicit capability. Anonymous calendar capabilities are default-only.
        - freeBusy, mailTips, calendarSharing, anonymousCalendarSharing: one level per feature. The
          chosen level is allowed, higher levels are blocked and lower ones removed; blocked or
          inherit applies to every level.
          Capability calls are delegated: the capability service rejects app-only callers without an
          Exchange or Global Administrator role, so they run through GDAP instead.
        A partner that does not exist yet is created. Returns a result message.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        # Empty for the default policy
        [string]$PartnerTenantId,
        [Parameter(Mandatory = $true)]
        [hashtable]$Settings
    )

    $IsDefault = [string]::IsNullOrWhiteSpace($PartnerTenantId)
    $ParsedId = [guid]::Empty
    if (-not $IsDefault -and -not [guid]::TryParse($PartnerTenantId, [ref]$ParsedId)) {
        throw [System.ArgumentException]::new("'$PartnerTenantId' is not a tenant ID.")
    }
    $BaseUri = 'https://graph.microsoft.com/v1.0/policies/crossTenantAccessPolicy'
    $TrustFlags = @('isMfaAccepted', 'isCompliantDeviceAccepted', 'isHybridAzureADJoinedDeviceAccepted')
    $InheritTrust = "$($Settings['inboundTrust'])" -eq 'inherit'
    $SetsTrust = -not $InheritTrust -and $TrustFlags.Where({ $Settings.ContainsKey($_) }).Count -gt 0
    $SetsRedemption = $Settings.ContainsKey('inboundAllowed') -or $Settings.ContainsKey('outboundAllowed')
    if ($IsDefault -and ($InheritTrust -or $SetsRedemption)) {
        throw [System.ArgumentException]::new('Trust inheritance and automatic redemption can only be set on a partner organisation.')
    }

    $Body = @{}
    foreach ($Direction in 'b2bCollaborationInbound', 'b2bCollaborationOutbound', 'b2bDirectConnectInbound', 'b2bDirectConnectOutbound') {
        if (-not $Settings.ContainsKey($Direction)) { continue }
        $Access = "$($Settings[$Direction])"
        if ($Access -eq 'inherit' -and -not $IsDefault) {
            $Body[$Direction] = $null
            continue
        }
        if ($Access -notin 'allowed', 'blocked') {
            throw [System.ArgumentException]::new("$Direction must be allowed or blocked$(if (-not $IsDefault) { ', or inherit' }), not '$Access'.")
        }
        $Body[$Direction] = @{
            usersAndGroups = @{ accessType = $Access; targets = @(@{ target = 'AllUsers'; targetType = 'user' }) }
            applications   = @{ accessType = $Access; targets = @(@{ target = 'AllApplications'; targetType = 'application' }) }
        }
    }

    foreach ($Direction in 'm365CollaborationInbound', 'm365CollaborationOutbound') {
        if (-not $Settings.ContainsKey($Direction)) { continue }
        $Access = "$($Settings[$Direction])"
        if ($Access -eq 'inherit' -and -not $IsDefault) {
            $Body[$Direction] = $null
        }
        elseif ($Access -in 'allowed', 'blocked') {
            $TargetProperty = if ($Direction -eq 'm365CollaborationInbound') { 'users' } else { 'usersAndGroups' }
            $Body[$Direction] = @{ $TargetProperty = @{ accessType = $Access; targets = @(@{ target = 'AllUsers'; targetType = 'user' }) } }
        }
        else {
            throw [System.ArgumentException]::new("$Direction must be allowed or blocked$(if (-not $IsDefault) { ', or inherit' }), not '$Access'.")
        }
    }

    $CapabilityNames = @(
        'crossTenantCalendarAvailabilityBasic', 'crossTenantCalendarAvailabilityLimitedDetails',
        'crossTenantMailTipsLimited', 'crossTenantMailTipsAll',
        'crossTenantCalendarSharingFreeBusySimple', 'crossTenantCalendarSharingFreeBusyDetail',
        'crossTenantCalendarSharingFreeBusyReviewer'
    )
    $AnonymousNames = @(
        'anonymousCalendarSharingFreeBusySimple', 'anonymousCalendarSharingFreeBusyDetail',
        'anonymousCalendarSharingFreeBusyReviewer'
    )
    $CapabilitySettings = @{}
    foreach ($Name in ($CapabilityNames + $AnonymousNames)) {
        if ($Settings.ContainsKey($Name)) { $CapabilitySettings[$Name] = $Settings[$Name] }
    }
    $Families = [ordered]@{
        freeBusy                 = [ordered]@{ basic = 'crossTenantCalendarAvailabilityBasic'; limitedDetails = 'crossTenantCalendarAvailabilityLimitedDetails' }
        mailTips                 = [ordered]@{ limited = 'crossTenantMailTipsLimited'; all = 'crossTenantMailTipsAll' }
        calendarSharing          = [ordered]@{ simple = 'crossTenantCalendarSharingFreeBusySimple'; detail = 'crossTenantCalendarSharingFreeBusyDetail'; reviewer = 'crossTenantCalendarSharingFreeBusyReviewer' }
        anonymousCalendarSharing = [ordered]@{ simple = 'anonymousCalendarSharingFreeBusySimple'; detail = 'anonymousCalendarSharingFreeBusyDetail'; reviewer = 'anonymousCalendarSharingFreeBusyReviewer' }
    }
    foreach ($Family in $Families.Keys) {
        if (-not $Settings.ContainsKey($Family)) { continue }
        $Level = "$($Settings[$Family])"
        $LevelKeys = @($Families[$Family].Keys)
        if ($Level -notin ($LevelKeys + @('blocked', 'inherit'))) {
            throw [System.ArgumentException]::new("$Family must be one of $($LevelKeys -join ', '), blocked, or inherit, not '$Level'.")
        }
        $Chosen = [array]::IndexOf($LevelKeys, $Level)
        for ($i = 0; $i -lt $LevelKeys.Count; $i++) {
            $Name = $Families[$Family][$LevelKeys[$i]]
            if ($CapabilitySettings.ContainsKey($Name)) {
                throw [System.ArgumentException]::new("Set $Family or its individual capabilities, not both.")
            }
            # The chosen level is allowed; higher levels are blocked so a partner cannot inherit more detail from the default
            $CapabilitySettings[$Name] = if ($Chosen -lt 0) { $Level }
            elseif ($i -eq $Chosen) { 'allowed' }
            elseif ($i -gt $Chosen) { 'blocked' }
            else { 'inherit' }
        }
    }

    $Changes = [ordered]@{}
    foreach ($Name in ($CapabilityNames + $AnonymousNames)) {
        if (-not $CapabilitySettings.ContainsKey($Name)) { continue }
        if (-not $IsDefault -and $Name -in $AnonymousNames) {
            throw [System.ArgumentException]::new("$Name can only be set on the default policy.")
        }
        $Access = "$($CapabilitySettings[$Name])"
        if ($Access -notin 'allowed', 'blocked', 'inherit') {
            throw [System.ArgumentException]::new("$Name must be allowed, blocked, or inherit, not '$Access'.")
        }
        $Changes[$Name] = $Access
    }

    if ($Body.Count -eq 0 -and $Changes.Count -eq 0 -and -not $SetsTrust -and -not $InheritTrust -and -not $SetsRedemption) {
        throw [System.ArgumentException]::new('No settings to change.')
    }

    $Existing = $null
    if (-not $IsDefault) {
        $Existing = @(New-GraphGetRequest -uri "$BaseUri/partners" -tenantid $TenantFilter -AsApp $true).Where({ $_.tenantId -eq $PartnerTenantId }, 'First')[0]
    }

    if ($InheritTrust) {
        $Body['inboundTrust'] = $null
    }
    elseif ($SetsTrust) {
        $CurrentTrust = $Existing.inboundTrust
        if (-not $CurrentTrust) {
            $CurrentTrust = (New-GraphGetRequest -uri "$BaseUri/default?`$select=inboundTrust" -tenantid $TenantFilter -AsApp $true).inboundTrust
            if (-not $CurrentTrust) { throw 'Could not read the current inbound trust settings - refusing a blind write.' }
        }
        $Trust = @{}
        foreach ($Flag in $TrustFlags) {
            $Trust[$Flag] = if ($Settings.ContainsKey($Flag)) { "$($Settings[$Flag])" -eq 'true' } else { $CurrentTrust.$Flag -eq $true }
        }
        $Body['inboundTrust'] = $Trust
    }

    if ($SetsRedemption) {
        $Consent = @{}
        foreach ($Flag in 'inboundAllowed', 'outboundAllowed') {
            $Consent[$Flag] = if ($Settings.ContainsKey($Flag)) { "$($Settings[$Flag])" -eq 'true' } else { $Existing.automaticUserConsentSettings.$Flag -eq $true }
        }
        $Body['automaticUserConsentSettings'] = $Consent
    }

    $PolicyUri = if ($IsDefault) { "$BaseUri/default" } else { "$BaseUri/partners/$PartnerTenantId" }
    $ExistingCapabilities = @()
    if ($Changes.Count -gt 0 -and ($IsDefault -or $Existing)) {
        $ExistingCapabilities = @(New-GraphGetRequest -uri "$PolicyUri/m365Capabilities" -tenantid $TenantFilter)
    }
    $CapabilitiesByType = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($Capability in $ExistingCapabilities) {
        $Type = [string]$Capability.'@odata.type'
        if (-not $Type.StartsWith('#microsoft.graph.')) { continue }
        $Name = $Type.Substring('#microsoft.graph.'.Length)
        if (-not $Changes.Contains($Name)) { continue }
        if ($CapabilitiesByType.ContainsKey($Name) -or -not $Capability.name) {
            throw "Cannot update $Name because Graph returned an ambiguous capability or no name."
        }
        $CapabilitiesByType.Add($Name, $Capability)
    }
    if ($IsDefault -and $Body.Count -gt 0) {
        $null = New-GraphPostRequest -uri "$BaseUri/default" -tenantid $TenantFilter -type PATCH -body ([CIPP.CippJson]::ToJson($Body, 10)) -AsApp $true
    }
    elseif (-not $IsDefault -and $Existing -and $Body.Count -gt 0) {
        $null = New-GraphPostRequest -uri $PolicyUri -tenantid $TenantFilter -type PATCH -body ([CIPP.CippJson]::ToJson($Body, 10)) -AsApp $true
    }
    elseif (-not $IsDefault -and -not $Existing) {
        $Body['tenantId'] = $PartnerTenantId
        $null = New-GraphPostRequest -uri "$BaseUri/partners" -tenantid $TenantFilter -type POST -body ([CIPP.CippJson]::ToJson($Body, 10)) -AsApp $true
    }

    foreach ($Name in $Changes.Keys) {
        $Current = $CapabilitiesByType[$Name]
        $CapabilityKey = if ($Current) { [uri]::EscapeDataString($Current.name) }
        if ($Changes[$Name] -eq 'inherit') {
            if ($Current) {
                $null = New-GraphPostRequest -uri "$PolicyUri/m365Capabilities/$CapabilityKey" -tenantid $TenantFilter -type DELETE
            }
            continue
        }
        $CapabilityBody = @{
            '@odata.type' = "#microsoft.graph.$Name"
            inboundAccess = @{
                isAllowed      = $Changes[$Name] -eq 'allowed'
                resourceScopes = @{
                    included = @(@{ resourceId = 'All'; resourceType = $(if ($Name -like '*CalendarSharing*') { 'group' } else { 'user' }) })
                    excluded = @()
                }
            }
        }
        if ($Current) {
            $null = New-GraphPostRequest -uri "$PolicyUri/m365Capabilities/$CapabilityKey" -tenantid $TenantFilter -type PATCH -body ([CIPP.CippJson]::ToJson($CapabilityBody, 10))
        }
        else {
            $null = New-GraphPostRequest -uri "$PolicyUri/m365Capabilities" -tenantid $TenantFilter -type POST -body ([CIPP.CippJson]::ToJson($CapabilityBody, 10))
        }
    }

    if ($IsDefault) { return 'Updated the default cross-tenant access settings. Changes can take a minute to show.' }
    if ($Existing) { return "Updated partner organisation $PartnerTenantId. Changes can take a minute to show." }
    return "Added partner organisation $PartnerTenantId. It can take a minute to show in the list."
}
