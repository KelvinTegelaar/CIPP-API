function Set-CIPPRemoteDomain {
    <#
    .SYNOPSIS
        Creates a remote domain, or updates the one that already covers the same domain name.
    .DESCRIPTION
        The remote domain is matched on DomainName, so '*' always addresses the Default remote domain.
        An existing remote domain is only renamed with ExistingOnly, so a deploy never renames what a tenant already has.
        Only the settings present on Settings are written; the rest are left as they are in the tenant.
    .PARAMETER Settings
        Object with DomainName, optionally Name, and any of the remote domain settings.
    .PARAMETER ExistingOnly
        Throw instead of creating the remote domain when the tenant has none for the domain name.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$TenantFilter,
        [Parameter(Mandatory = $true)]$Settings,
        $APIName = 'Set Remote Domain',
        [switch]$ExistingOnly,
        $Headers
    )

    # Azure Functions hands a JSON body over as a dictionary, whose keys are not properties.
    if ($Settings -is [System.Collections.IDictionary]) { $Settings = [pscustomobject]$Settings }
    $DomainName = "$($Settings.DomainName)".Trim()
    if (-not $DomainName) { throw [System.ArgumentException]::new('A domain name is required.') }

    $Params = @{}
    foreach ($Field in @('AllowedOOFType', 'AutoReplyEnabled', 'AutoForwardEnabled', 'DeliveryReportEnabled', 'NDREnabled', 'MeetingForwardNotificationEnabled', 'TNEFEnabled', 'CharacterSet', 'NonMimeCharacterSet')) {
        $Property = $Settings.PSObject.Properties[$Field]
        if ($null -eq $Property) { continue }
        $Value = $Property.Value
        if ($Value -is [System.Management.Automation.PSCustomObject] -and $null -ne $Value.PSObject.Properties['value']) { $Value = $Value.value }
        $Blank = [string]::IsNullOrWhiteSpace("$Value")
        if ($Field -eq 'AllowedOOFType') {
            if ($Blank) { continue }
            if ($Value -notin @('External', 'ExternalLegacy', 'InternalLegacy', 'None')) {
                throw [System.ArgumentException]::new("'$Value' is not a valid out of office type.")
            }
            $Params[$Field] = "$Value"
        } elseif ($Field -in @('CharacterSet', 'NonMimeCharacterSet')) {
            $Params[$Field] = if ($Blank) { $null } else { "$Value".Trim() }
        } elseif ($Blank -or "$Value" -eq 'null') {
            # Only TNEF has a third state: unset leaves the choice to the sender's Outlook.
            if ($Field -eq 'TNEFEnabled') { $Params[$Field] = $null }
        } else {
            $Params[$Field] = if ($Value -is [string]) { $Value.Trim() -in @('true', '1') } else { [bool]$Value }
        }
    }

    $Existing = $null
    foreach ($Domain in New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-RemoteDomain') {
        if ($Domain.DomainName -eq $DomainName) { $Existing = $Domain; break }
    }

    $Name = "$($Settings.Name)".Trim()
    if ($Existing) {
        $Identity = "$($Existing.Guid)"
        if ($ExistingOnly -and $Name -and $DomainName -ne '*' -and $Name -ne $Existing.Name) { $Params.Name = $Name }
        $Verb = 'Updated'
    } elseif ($ExistingOnly) {
        throw [System.Management.Automation.ItemNotFoundException]::new("No remote domain for $DomainName was found.")
    } else {
        if (-not $Name) { $Name = $DomainName }
        $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'New-RemoteDomain' -cmdParams @{ Name = $Name; DomainName = $DomainName } -useSystemMailbox $true
        $Identity = $Name
        $Verb = 'Created'
    }
    if ($Params.Count -gt 0) {
        try {
            $null = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Set-RemoteDomain' -cmdParams (@{ Identity = $Identity } + $Params) -useSystemMailbox $true
        } catch {
            if ($Verb -ne 'Created') { throw }
            throw [System.Exception]::new("Remote domain $DomainName was created with the Exchange default settings, but its settings could not be applied: $($_.Exception.Message)", $_.Exception)
        }
    }

    $Result = "$Verb remote domain $DomainName."
    Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Result -sev Info
    return $Result
}
