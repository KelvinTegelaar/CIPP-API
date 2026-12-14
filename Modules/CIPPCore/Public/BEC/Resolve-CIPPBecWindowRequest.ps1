function Resolve-CIPPBecWindowRequest {
    <#
    .SYNOPSIS
        Validates the analysis window a BEC run was asked for.
    .DESCRIPTION
        Accepts one of: WindowDays (1-30), WindowHours (1-23), or WindowStart with an optional WindowEnd
        (ISO 8601, read as UTC; the end defaults to the run's start time). Returns the parameters to splat
        onto New-CIPPBecRunRequest: an empty hashtable when nothing was given (the run decides). Throws an
        ArgumentException for a mixture, an unparseable value or a range outside the limits. The run
        notes which logs the tenant's license cuts short.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $WindowDays,
        $WindowHours,
        $WindowStart,
        $WindowEnd
    )

    $Given = { param($Value) $null -ne $Value -and -not [string]::IsNullOrWhiteSpace([string]$Value) }
    $HasDays = & $Given $WindowDays
    $HasHours = & $Given $WindowHours
    $HasStart = & $Given $WindowStart
    $HasEnd = & $Given $WindowEnd

    if ((@($HasDays, $HasHours, ($HasStart -or $HasEnd)) -eq $true).Count -gt 1) {
        throw [System.ArgumentException]::new('Give only one of windowDays, windowHours, or windowStart (with an optional windowEnd)')
    }
    if ($HasDays) {
        $Days = [string]$WindowDays -as [int]
        if ($null -eq $Days -or $Days -lt 1 -or $Days -gt 30) { throw [System.ArgumentException]::new('windowDays must be a whole number of days between 1 and 30') }
        return @{ WindowDays = $Days }
    }
    if ($HasHours) {
        $Hours = [string]$WindowHours -as [int]
        if ($null -eq $Hours -or $Hours -lt 1 -or $Hours -gt 23) { throw [System.ArgumentException]::new('windowHours must be a whole number of hours between 1 and 23') }
        return @{ WindowHours = $Hours }
    }
    if (-not ($HasStart -or $HasEnd)) { return @{} }
    if (-not $HasStart) { throw [System.ArgumentException]::new('windowEnd needs a windowStart') }

    $ToUtc = {
        param($Value, $Name)
        # a JSON body may already carry a parsed date; a value without an offset is UTC
        if ($Value -is [datetime]) {
            if ($Value.Kind -eq [DateTimeKind]::Unspecified) { return [datetime]::SpecifyKind($Value, [DateTimeKind]::Utc) }
            return $Value.ToUniversalTime()
        }
        if ($Value -is [DateTimeOffset]) { return $Value.UtcDateTime }
        $Parsed = [datetime]::MinValue
        $Styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
        if (-not [datetime]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, $Styles, [ref]$Parsed)) {
            throw [System.ArgumentException]::new("$Name must be an ISO 8601 date and time")
        }
        $Parsed
    }
    $Start = & $ToUtc $WindowStart 'windowStart'
    $End = if ($HasEnd) { & $ToUtc $WindowEnd 'windowEnd' } else { $null }
    $Now = [datetime]::UtcNow
    # a few minutes either way allow for the browser's clock
    $Skew = [timespan]::FromMinutes(5)
    if ($End -and $End -gt $Now + $Skew) { throw [System.ArgumentException]::new('windowEnd cannot be in the future') }
    $RangeEnd = if ($End) { $End } else { $Now }
    if ($Start -ge $RangeEnd) { throw [System.ArgumentException]::new('windowStart must be before windowEnd') }
    if (($RangeEnd - $Start).TotalMinutes -lt 15) { throw [System.ArgumentException]::new('The window must be at least 15 minutes long') }
    if ($Start -lt $Now.AddDays(-30) - $Skew) { throw [System.ArgumentException]::new('windowStart cannot be more than 30 days ago') }

    $Window = @{ WindowStart = $Start.ToString('o') }
    if ($End) { $Window.WindowEnd = $End.ToString('o') }
    return $Window
}
