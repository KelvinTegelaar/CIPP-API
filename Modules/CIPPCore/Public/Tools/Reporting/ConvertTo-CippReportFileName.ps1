function ConvertTo-CippReportFileName {
    <#
    .SYNOPSIS
        Sanitizes a report filename stem and optionally appends a file extension.
    .DESCRIPTION
        Replaces any character outside [a-zA-Z0-9_-] with '_' so generated report
        filenames are safe for Content-Disposition headers and attachments.
    .FUNCTIONALITY
        Internal
    .PARAMETER Name
        The raw filename stem to sanitize.
    .PARAMETER Extension
        Optional file extension to append, without the leading dot (e.g. 'pdf').
    .EXAMPLE
        ConvertTo-CippReportFileName -Name "Executive_Report_$TenantFilter" -Extension 'pdf'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory, Position = 0)]
        [AllowEmptyString()]
        [string]$Name,

        [string]$Extension
    )

    $Safe = $Name -replace '[^a-zA-Z0-9_\-]', '_'
    if ($Extension) { return "$Safe.$Extension" }
    $Safe
}
