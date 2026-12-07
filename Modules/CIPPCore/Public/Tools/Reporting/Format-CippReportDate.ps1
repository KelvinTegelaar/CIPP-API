function Format-CippReportDate {
    <#
    .SYNOPSIS
        Print a date in a report, in the branding's date pattern.
    .DESCRIPTION
        Every date a server-rendered report prints goes through here so the whole report follows one
        pattern (from Get-CippReportDateFormat). The date is printed as given: convert it to the
        report's timezone first. The styles are cut from the one pattern:

                        D MMMM YYYY          MMMM D, YYYY              DD.MM.YYYY
          Long          4 December 2026      December 4, 2026          04.12.2026
          Medium        4 Dec 2026           Dec 4, 2026               04.12.2026
          Short         04/12/2026           12/4/2026                 04.12.2026
          DateTime      4 Dec 2026, 14:05    Dec 4, 2026, 02:05 PM     04.12.2026 14:05
          LongDateTime  4 December 2026 14:05  December 4, 2026 02:05 PM  04.12.2026 14:05
          LongMonthDay  4 December           December 4                04.12
          MonthDay      4 Dec                Dec 4                     04.12

        Month names are English. Times are AM/PM when the pattern runs month, day, year.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Date,
        [ValidateSet('Long', 'Medium', 'Short', 'DateTime', 'LongDateTime', 'LongMonthDay', 'MonthDay')][string]$Style = 'Long',
        [string]$DateFormat = 'D MMMM YYYY'
    )

    if (-not $DateFormat) { $DateFormat = 'D MMMM YYYY' }
    $Long = $DateFormat -creplace 'Y', 'y' -creplace 'D', 'd'
    $Medium = $Long -creplace 'MMMM', 'MMM'
    $Named = $Long -cmatch 'MMM'
    $Day = $Long.IndexOf('d'); $Month = $Long.IndexOf('M'); $Year = $Long.IndexOf('y')
    $Time = if ($Month -lt $Day -and $Day -lt $Year) { 'hh:mm tt' } else { 'HH:mm' }
    $Pattern = switch ($Style) {
        'Long' { $Long }
        'Medium' { $Medium }
        'Short' {
            if (-not $Named) { $Long } elseif ($Year -lt $Month) { 'yyyy-MM-dd' } elseif ($Month -lt $Day) { 'M/d/yyyy' } else { 'dd/MM/yyyy' }
        }
        'DateTime' { if ($Named) { "$Medium, $Time" } else { "$Medium $Time" } }
        'LongDateTime' { "$Long $Time" }
        'LongMonthDay' { $Long -creplace '[ ,./-]*y+[ ,./-]*', '' }
        'MonthDay' { $Medium -creplace '[ ,./-]*y+[ ,./-]*', '' }
    }
    $Date.ToString($Pattern, [cultureinfo]::InvariantCulture)
}
