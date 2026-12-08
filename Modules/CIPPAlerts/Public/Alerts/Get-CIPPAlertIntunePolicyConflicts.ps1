function Get-CIPPAlertIntunePolicyConflicts {
    <#
    .FUNCTIONALITY
        Entrypoint
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $false)]
        [Alias('input')]
        $InputValue,
        $TenantFilter
    )

    # Normalize JSON/string input to object when possible
    if ($InputValue -is [string]) {
        try {
            if ($InputValue.Trim().StartsWith('{')) {
                $InputValue = $InputValue | ConvertFrom-Json -ErrorAction Stop
            }
        } catch {
            # Leave as-is if parsing fails
        }
    }

    $Config = [ordered]@{
        AlertEachIssue      = $false   # align with AlertEachAdmin convention (false = aggregated)
        IncludePolicies     = $true
        IncludeApplications = $true
        AlertConflicts      = $true
        AlertErrors         = $true
        MinFailedDevices    = 1
        MinFailedPercentage = 0
    }

    if ($InputValue -is [hashtable] -or $InputValue -is [pscustomobject]) {
        # Primary key follows AlertEach* convention; legacy Aggregate supported (true == aggregated)
        if ($null -ne $InputValue.AlertEachIssue) { $Config.AlertEachIssue = [bool]$InputValue.AlertEachIssue }
        if ($null -ne $InputValue.Aggregate) { $Config.AlertEachIssue = -not [bool]$InputValue.Aggregate }

        $Config.IncludePolicies = if ($null -ne $InputValue.IncludePolicies) { [bool]$InputValue.IncludePolicies } else { $Config.IncludePolicies }
        $Config.IncludeApplications = if ($null -ne $InputValue.IncludeApplications) { [bool]$InputValue.IncludeApplications } else { $Config.IncludeApplications }
        $Config.AlertConflicts = if ($null -ne $InputValue.AlertConflicts) { [bool]$InputValue.AlertConflicts } else { $Config.AlertConflicts }
        $Config.AlertErrors = if ($null -ne $InputValue.AlertErrors) { [bool]$InputValue.AlertErrors } else { $Config.AlertErrors }
        # An empty number field arrives as '' and keeps the default
        if ($null -ne ($InputValue.MinFailedDevices -as [int]) -and "$($InputValue.MinFailedDevices)" -ne '') { $Config.MinFailedDevices = [int]$InputValue.MinFailedDevices }
        if ($null -ne ($InputValue.MinFailedPercentage -as [double]) -and "$($InputValue.MinFailedPercentage)" -ne '') { $Config.MinFailedPercentage = [double]$InputValue.MinFailedPercentage }
    } elseif ($InputValue -is [bool]) {
        # Back-compat for boolean toggle used as Aggregate previously
        $Config.AlertEachIssue = -not [bool]$InputValue
    }

    if (-not $Config.IncludePolicies -and -not $Config.IncludeApplications) {
        return
    }

    $AlertableStatuses = @(
        if ($Config.AlertErrors) { 'error' }
        if ($Config.AlertConflicts) { 'conflict' }
    )

    if (-not $AlertableStatuses -and -not ($Config.IncludeApplications -and $Config.AlertErrors)) {
        return
    }

    $HasLicense = Test-CIPPStandardLicense -StandardName 'IntunePolicyStatus' -TenantFilter $TenantFilter -Preset Intune -SkipLog
    if (-not $HasLicense) {
        return
    }

    $Issues = [System.Collections.Generic.List[object]]::new()
    $ReadFailed = $false

    if ($Config.IncludePolicies -and $AlertableStatuses) {
        $PolicySources = @(
            @{ Type = 'IntuneDeviceCompliancePolicies'; Kind = 'Compliance' }
            @{ Type = 'IntuneDeviceConfigurations'; Kind = 'Configuration' }
            # These families have no deviceStatuses; their device rows are cached from the configuration policy devices report
            @{ Type = 'IntuneConfigurationPolicies'; Kind = 'Settings catalog'; Report = $true }
            @{ Type = 'IntuneGroupPolicyConfigurations'; Kind = 'Administrative template'; Report = $true }
            @{ Type = 'IntuneIntents'; Kind = 'Endpoint security'; Report = $true }
        )

        foreach ($Source in $PolicySources) {
            try {
                $PolicyItems = Get-CIPPDbItem -TenantFilter $TenantFilter -Type $Source.Type | Where-Object { $_.RowKey -notlike '*-Count' }
                foreach ($PolicyItem in $PolicyItems) {
                    $Policy = try { $PolicyItem.Data | ConvertFrom-Json -ErrorAction Stop } catch { $null }
                    if (-not $Policy.id) { continue }

                    # Settings catalog policies carry name instead of displayName
                    $PolicyName = $Policy.displayName ?? $Policy.name
                    # Endpoint security policies built on the settings catalog live in the same collection
                    $Kind = if ($Policy.templateReference.templateFamily -like 'endpointSecurity*') { 'Endpoint security' } else { $Source.Kind }
                    $StatusType = if ($Source.Report) { "IntuneConfigurationPolicyDevices_$($Policy.id)" } else { "$($Source.Type)_$($Policy.id)" }
                    $StatusItems = Get-CIPPDbItem -TenantFilter $TenantFilter -Type $StatusType | Where-Object { $_.RowKey -notlike '*-Count' }
                    foreach ($StatusItem in $StatusItems) {
                        $State = try { $StatusItem.Data | ConvertFrom-Json -ErrorAction Stop } catch { $null }
                        $Status = if ($Source.Report) { $State.ReportStatus } else { $State.status }
                        if (-not $Status -or ($AlertableStatuses -notcontains "$Status".ToLowerInvariant())) { continue }
                        $DeviceName = if ($Source.Report) { $State.DeviceName } else { $State.deviceDisplayName }
                        $UserPrincipalName = if ($Source.Report) { $State.UPN } else { $State.userPrincipalName }
                        # Device-context rows have no user
                        $ForUser = if ($UserPrincipalName) { " for $UserPrincipalName" }

                        # UPN, not UserPrincipalName, so Id (policy + device + user) stays the lifecycle key:
                        # keyed on the user, a user's second failing policy or device would be dropped as a duplicate
                        $Issues.Add([PSCustomObject]@{
                                Id          = "$($Policy.id)|$($State.id)"
                                Message     = "$Kind policy '$PolicyName' is $Status on device '$DeviceName'$ForUser."
                                Tenant      = $TenantFilter
                                Type        = 'Policy'
                                PolicyType  = $Kind
                                PolicyName  = $PolicyName
                                IssueStatus = $Status
                                DeviceName  = $DeviceName
                                UPN         = $UserPrincipalName
                                DeviceId    = if ($Source.Report) { $State.IntuneDeviceId } else { $State.id }
                            })
                    }
                }
            } catch {
                $ReadFailed = $true
                $ErrorMessage = Get-CippException -Exception $_
                Write-LogMessage -API 'Alerts' -tenant $TenantFilter -message "Failed to read cached $($Source.Kind) policy states: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
            }
        }
    }

    if ($Config.IncludeApplications -and $Config.AlertErrors) {
        try {
            $AppItems = Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'IntuneAppInstallStatusAggregate' | Where-Object { $_.RowKey -notlike '*-Count' }
            # No host means no link; the finding is still reported
            $CIPPHost = try { Get-CIPPHostname } catch { $null }
            foreach ($AppItem in $AppItems) {
                $App = try { $AppItem.Data | ConvertFrom-Json -ErrorAction Stop } catch { $null }
                $FailedDevices = [int]$App.failedDeviceCount
                if (-not $App -or $FailedDevices -le 0 -or $FailedDevices -lt $Config.MinFailedDevices -or [double]$App.failedDevicePercentage -lt $Config.MinFailedPercentage) { continue }

                # Separate app objects can share a name; the version tells them apart
                $Version = if ($App.appVersion) { " version $($App.appVersion)" }
                $Devices = @(foreach ($Device in @($App.failedDevices)[0..4]) {
                        if (-not $Device.deviceName) { continue }
                        $DeviceError = @($Device.errorText, $Device.errorCode).Where({ $_ }) -join ' '
                        if ($DeviceError) { "$($Device.deviceName) ($DeviceError)" } else { $Device.deviceName }
                    })
                $DeviceText = if ($Devices) {
                    $More = if ($FailedDevices -gt $Devices.Count) { " and $($FailedDevices - $Devices.Count) more" }
                    ": $($Devices -join ', ')$More"
                }

                # Id is the app id, so a changing count or percentage stays the same alert
                $Issues.Add([PSCustomObject]@{
                        Id                = $App.id
                        Message           = "App '$($App.displayName)'$Version failed to install on $($App.failedDeviceCount) device(s) ($($App.failedDevicePercentage)%)$DeviceText."
                        Tenant            = $TenantFilter
                        Type              = 'Application'
                        AppName           = $App.displayName
                        AppVersion        = $App.appVersion
                        AppId             = $App.id
                        AppDetailUrl      = if ($CIPPHost) { "https://$CIPPHost/endpoint/applications/list/app/install-failures?appId=$($App.id)&tenantFilter=$TenantFilter" }
                        IssueStatus       = 'failed'
                        FailedDeviceCount = [int]$App.failedDeviceCount
                        FailedUserCount   = [int]$App.failedUserCount
                        FailedPercentage  = $App.failedDevicePercentage
                        Platform          = $App.platform
                    })
            }
        } catch {
            $ReadFailed = $true
            $ErrorMessage = Get-CippException -Exception $_
            Write-LogMessage -API 'Alerts' -tenant $TenantFilter -message "Failed to read cached Intune app install status: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        }
    }

    # A failed cache read means the picture is incomplete: "could not check" is not "clear".
    if ($ReadFailed) {
        return
    }

    if (-not $Issues) {
        $AlertData = $null
    } elseif (-not $Config.AlertEachIssue) {
        $PolicyCount = ($Issues | Where-Object { $_.Type -eq 'Policy' }).Count
        $AppCount = ($Issues | Where-Object { $_.Type -eq 'Application' }).Count

        $AlertData = @([PSCustomObject]@{
                Message      = "Found $PolicyCount policy issues and $AppCount application issues in Intune."
                Tenant       = $TenantFilter
                PolicyIssues = $PolicyCount
                AppIssues    = $AppCount
                Issues       = $Issues
            })
    } else {
        $AlertData = $Issues
    }

    Write-AlertTrace -cmdletName $MyInvocation.MyCommand -tenantFilter $TenantFilter -data $AlertData
}
