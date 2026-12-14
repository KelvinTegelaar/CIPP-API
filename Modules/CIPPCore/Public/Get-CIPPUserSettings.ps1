function Get-CIPPUserSettings {
    <#
    .SYNOPSIS
        Resolves a CIPP user's effective settings from the organisation row and their own row.
    .DESCRIPTION
        The organisation (allUsers) row holds the defaults. A user's own value wins unless the
        setting is enforced. The user's row is trimmed to the values that differ from the
        organisation's, so a later change to a default reaches everyone who never changed it.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Username
    )

    # Settings an admin may lock to the organisation value
    $EnforceableKeys = @('offboardingDefaults', 'userAttributes', 'usageLocation', 'portalLinks')
    # Settings a user can always change for themselves
    $DefaultKeys = @('tablePageSize', 'defaultTestSuite', 'persistFilters', 'showTenantNames', 'absoluteDates', 'bookmarkSidebar', 'bookmarkPopover', 'bookmarkReorderMode', 'compactNav', 'showRecentTenants', 'disableQuickHelp')
    # Per-browser settings, never stored or served
    $DeviceKeys = @('tableViewMode')
    $ManagedKeys = [System.Collections.Generic.List[string]]::new()
    $ManagedKeys.AddRange([string[]]$EnforceableKeys)
    $ManagedKeys.AddRange([string[]]$DefaultKeys)

    $Table = Get-CippTable -tablename 'UserSettings'

    $ConvertRow = {
        param($Entity)
        if (!$Entity -or !$Entity.JSON) { return $null }
        try {
            return $Entity.JSON | ConvertFrom-Json -Depth 10 -ErrorAction Stop
        } catch {
            Write-Warning "UserSettings JSON for '$($Entity.RowKey)' had a key case collision, self-healing: $($_.Exception.Message)"
            try {
                $Hash = $Entity.JSON | ConvertFrom-Json -Depth 10 -AsHashtable
                if ($Hash.offboardingDefaults -is [System.Collections.IDictionary]) {
                    $Offboarding = $Hash.offboardingDefaults
                    $Variants = @($Offboarding.Keys | Where-Object { $_ -ieq 'keepCopy' })
                    if ($Variants.Count -gt 0) {
                        $CanonicalValue = if ($Offboarding.Contains('KeepCopy')) { $Offboarding['KeepCopy'] } else { $Offboarding[$Variants[0]] }
                        foreach ($Variant in $Variants) { $null = $Offboarding.Remove($Variant) }
                        $Offboarding['KeepCopy'] = $CanonicalValue
                    }
                }
                $HealedJson = $Hash | ConvertTo-Json -Depth 10 -Compress
                $Healed = $HealedJson | ConvertFrom-Json -Depth 10 -ErrorAction Stop
                $HealTable = Get-CippTable -tablename 'UserSettings'
                $HealTable.Force = $true
                Add-CIPPAzDataTableEntity @HealTable -Entity @{
                    JSON         = "$HealedJson"
                    RowKey       = "$($Entity.RowKey)"
                    PartitionKey = "$($Entity.PartitionKey)"
                }
                return $Healed
            } catch {
                Write-Warning "Failed to self-heal UserSettings JSON for '$($Entity.RowKey)': $($_.Exception.Message)"
                return $null
            }
        }
    }

    $TestOffboardingConfigured = {
        param($Offboarding)
        if (-not $Offboarding) { return $false }
        foreach ($Property in $Offboarding.PSObject.Properties) {
            if ($Property.Value -eq $true) { return $true }
            if ($Property.Name -eq 'OOO' -and -not (Test-CIPPHtmlIsEmpty -Html ([string]$Property.Value))) {
                return $true
            }
        }
        return $false
    }

    $ToJson = { param($Value) ConvertTo-Json -InputObject $Value -Depth 10 -Compress }

    $Org = & $ConvertRow (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'UserSettings' and RowKey eq 'allUsers'")
    $User = & $ConvertRow (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'UserSettings' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Username)'")

    $Enforced = [System.Collections.Generic.List[string]]::new()
    if ($Org -and $Org.PSObject.Properties.Name -contains 'enforcedSettings') {
        foreach ($Key in $Org.enforcedSettings) {
            if ($Key -in $EnforceableKeys) { $Enforced.Add($Key) }
        }
    } elseif (& $TestOffboardingConfigured $Org.offboardingDefaults) {
        # Rows saved before enforcement existed: configured organisation offboarding defaults always won
        $Enforced.Add('offboardingDefaults')
    }

    $OrgDefaults = [ordered]@{}
    if ($Org) {
        foreach ($Property in $Org.PSObject.Properties) {
            if ($Property.Name -notin $DeviceKeys -and $Property.Name -ne 'enforcedSettings') {
                $OrgDefaults[$Property.Name] = $Property.Value
            }
        }
    }

    $Overrides = [ordered]@{}
    if ($User) {
        foreach ($Key in $ManagedKeys) {
            $Value = $User.$Key
            if ($null -eq $Value) { continue }
            if ($Key -eq 'portalLinks') {
                if ($Key -in $Enforced) {
                    # The login hint stays personal even when the portal list is enforced
                    if ($null -eq $Value.Login_Hint) { continue }
                    $Value = [pscustomobject]@{ Login_Hint = $Value.Login_Hint }
                    if ($Value.Login_Hint -eq $OrgDefaults['portalLinks'].Login_Hint) { continue }
                }
            } elseif ($Key -in $Enforced) {
                continue
            }
            if ($Key -eq 'offboardingDefaults' -and -not (& $TestOffboardingConfigured $Value)) { continue }
            if ($OrgDefaults.Contains($Key) -and (& $ToJson $Value) -eq (& $ToJson $OrgDefaults[$Key])) { continue }
            $Overrides[$Key] = $Value
        }

        $TrimmedJson = & $ToJson $Overrides
        if ($TrimmedJson -ne (& $ToJson $User)) {
            $WriteTable = Get-CippTable -tablename 'UserSettings'
            $WriteTable.Force = $true
            Add-CIPPAzDataTableEntity @WriteTable -Entity @{
                JSON         = "$TrimmedJson"
                RowKey       = "$Username"
                PartitionKey = 'UserSettings'
            }
        }
    }

    $Settings = [ordered]@{}
    foreach ($Key in $OrgDefaults.Keys) { $Settings[$Key] = $OrgDefaults[$Key] }
    foreach ($Key in $Overrides.Keys) {
        if ($Key -eq 'portalLinks' -and $OrgDefaults['portalLinks']) {
            $Links = [ordered]@{}
            foreach ($Property in $OrgDefaults['portalLinks'].PSObject.Properties) { $Links[$Property.Name] = $Property.Value }
            foreach ($Property in $Overrides['portalLinks'].PSObject.Properties) { $Links[$Property.Name] = $Property.Value }
            $Settings[$Key] = [pscustomobject]$Links
        } else {
            $Settings[$Key] = $Overrides[$Key]
        }
    }

    return [pscustomobject]@{
        Settings                  = [pscustomobject]$Settings
        OrgDefaults               = [pscustomobject]$OrgDefaults
        UserOverrides             = [pscustomobject]$Overrides
        Enforced                  = $Enforced.ToArray()
        EnforceableKeys           = $EnforceableKeys
        ManagedKeys               = $ManagedKeys.ToArray()
        OffboardingDefaultsSource = $Overrides.Contains('offboardingDefaults') ? 'user' : 'allUsers'
    }
}
