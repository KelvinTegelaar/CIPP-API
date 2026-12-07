function ConvertTo-CippReportTime {
    <#
    .SYNOPSIS
        A moment in the instance's timezone, ready for Format-CippReportDate.
    .DESCRIPTION
        Takes a timestamp as Graph or a table returns it (text, DateTime or DateTimeOffset) and returns
        it in the configured timezone (CIPP_TIMEZONE), else UTC. Text without an offset is read as UTC.
        Returns nothing when the value is not a date. Only for real moments: a value that names a
        whole day, such as a daily usage figure, must be printed as given.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    [OutputType([DateTimeOffset])]
    param($Value)

    if ($null -eq $Value -or "$Value" -eq '') { return }
    $Moment = [DateTimeOffset]::MinValue
    if ($Value -is [DateTimeOffset]) { $Moment = $Value }
    elseif ($Value -is [datetime]) { $Moment = [DateTimeOffset]$Value }
    elseif (-not [DateTimeOffset]::TryParse("$Value", [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$Moment)) { return }
    $Zone = try { [TimeZoneInfo]::FindSystemTimeZoneById([string]$env:CIPP_TIMEZONE) } catch { [TimeZoneInfo]::Utc }
    [TimeZoneInfo]::ConvertTime($Moment, $Zone)
}
