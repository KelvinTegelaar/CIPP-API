function ConvertTo-CIPPTableKey {
    <#
    .SYNOPSIS
        Sanitizes a string for use as an Azure Table Storage PartitionKey or RowKey.
    .DESCRIPTION
        Replaces characters forbidden by Azure Table Storage ('/', '\', '#', '?') with
        the replacement string (default '_') and strips control characters
        (U+0000-U+001F, U+007F-U+009F).
    .FUNCTIONALITY
        Internal
    .PARAMETER Value
        The input string to sanitize.
    .PARAMETER Replacement
        Replacement string for '/', '\', '#' and '?'. Defaults to '_'.
    .EXAMPLE
        $RowKey = ConvertTo-CIPPTableKey -Value "$Type-$ItemId"
    .EXAMPLE
        $RowKey = ConvertTo-CIPPTableKey -Value ('{0}_to_{1}' -f $Old, $New) -Replacement '-'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Value,

        [string]$Replacement = '_'
    )

    ($Value -replace '[/\\#?]', $Replacement) -replace '[\u0000-\u001F\u007F-\u009F]', ''
}
