function Set-CIPPMailboxWorkingHours {
    <#
    .SYNOPSIS
        Set the working hours of a mailbox
    .DESCRIPTION
        Writes the work days, start time and end time to the mailbox settings of a user. Without a time
        zone the working hours use the time zone of the mailbox.
    .PARAMETER Days
        Day names, for example monday, tuesday.
    .PARAMETER StartTime
        Start of the working day as HH:mm.
    .PARAMETER EndTime
        End of the working day as HH:mm.
    .PARAMETER TimeZone
        Windows time zone name, for example 'GMT Standard Time'.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$UserId,
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [string[]]$Days,
        [string]$StartTime,
        [string]$EndTime,
        [string]$TimeZone,
        $Headers,
        $APIName = 'Set Mailbox Working Hours'
    )

    $WeekDays = 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'
    $WorkDays = @($WeekDays | Where-Object { $_ -in $Days })
    $TimePattern = '^([01]\d|2[0-3]):[0-5]\d$'
    if ($WorkDays.Count -eq 0 -or $WorkDays.Count -ne $Days.Count -or $StartTime -notmatch $TimePattern -or $EndTime -notmatch $TimePattern) {
        throw 'Working hours need work days, a start time and an end time, for example monday to friday, 09:00 and 17:00.'
    }

    try {
        # Mailbox settings of another user are only reachable app-only.
        $SettingsUri = "https://graph.microsoft.com/beta/users/$UserId/mailboxSettings"
        if (-not $TimeZone) { $TimeZone = (New-GraphGetRequest -uri $SettingsUri -tenantid $TenantFilter -AsApp $true).timeZone }
        $WorkingHours = @{ daysOfWeek = $WorkDays; startTime = "$($StartTime):00"; endTime = "$($EndTime):00" }
        if ($TimeZone) { $WorkingHours.timeZone = @{ name = $TimeZone } }
        $Body = ConvertTo-Json -Depth 5 -Compress -InputObject @{ workingHours = $WorkingHours }
        $null = New-GraphPOSTRequest -type PATCH -uri $SettingsUri -tenantid $TenantFilter -body $Body -AsApp $true
        $DayNames = $WorkDays | ForEach-Object { (Get-Culture).TextInfo.ToTitleCase($_) }
        $Message = "Set working hours for $UserId to $($DayNames -join ', ') $StartTime to $EndTime"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Message -Sev 'Info'
        return $Message
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Failed to set working hours for $UserId. Error: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Message -Sev 'Error' -LogData $ErrorMessage
        throw $Message
    }
}
