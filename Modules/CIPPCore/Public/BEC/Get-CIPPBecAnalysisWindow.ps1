function Get-CIPPBecAnalysisWindow {
    <#
    .SYNOPSIS
        The analysis window of a finished BEC run, and how to say it.
    .DESCRIPTION
        Reads the exact AnalysisWindowStart/End the run stored; a run without them covered
        AnalysisWindowDays up to ExtractedAt. Returns { Start, End, Days, Kind, Note, Label, Phrase }:
        Label reads "Last 4 hours", "Last 7 days" or "2 Dec 2026, 14:30 to 3 Dec 2026, 09:00", and Phrase
        the same inside a sentence ("in the last 4 hours", "between ... and ..."). Dates are in TimeZone, in the format the reports use.
    .PARAMETER Results
        The run's results payload.
    .PARAMETER DefaultDays
        Days for a run that recorded no window at all.
    .PARAMETER TimeZone
        Zone the custom-range dates are written in, UTC by default.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Results,
        [int]$DefaultDays = 7,
        [TimeZoneInfo]$TimeZone = [TimeZoneInfo]::Utc,
        [string]$DateFormat = 'MMMM D, YYYY'
    )

    $ToUtc = { param($Value) if (-not $Value) { return $null }; try { ([datetime]$Value).ToUniversalTime() } catch { $null } }
    $Days = [int]($Results.AnalysisWindowDays ?? $DefaultDays)
    if ($Days -lt 1) { $Days = $DefaultDays }
    $End = & $ToUtc $Results.AnalysisWindowEnd
    if (-not $End) { $End = & $ToUtc $Results.ExtractedAt }
    if (-not $End) { $End = [datetime]::UtcNow }
    $Start = & $ToUtc $Results.AnalysisWindowStart
    if (-not $Start) { $Start = $End.AddDays(-$Days) }
    $Kind = [string]($Results.AnalysisWindowKind ?? 'Days')

    if ($Kind -eq 'Custom') {
        $From = Format-CippReportDate -Date ([TimeZoneInfo]::ConvertTimeFromUtc($Start, $TimeZone)) -Style DateTime -DateFormat $DateFormat
        $To = Format-CippReportDate -Date ([TimeZoneInfo]::ConvertTimeFromUtc($End, $TimeZone)) -Style DateTime -DateFormat $DateFormat
        $Label = "$From to $To"
        $Phrase = "between $From and $To"
    } else {
        $Span = if ($Kind -eq 'Hours') { [int][Math]::Max(1, [Math]::Round(($End - $Start).TotalHours)) } else { $Days }
        $Unit = if ($Kind -eq 'Hours') { 'hour' } else { 'day' }
        $Text = "last $Span $Unit$(if ($Span -ne 1) { 's' })"
        $Label = "L$($Text.Substring(1))"
        $Phrase = "in the $Text"
    }

    [pscustomobject]@{
        Start   = $Start
        End     = $End
        Days    = $Days
        Kind    = $Kind
        Note    = [string]$Results.AnalysisWindowNote
        Label   = $Label
        Phrase  = $Phrase
    }
}
