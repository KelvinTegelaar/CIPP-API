function ConvertFrom-CIPPDlpTemplateEntity {
    <#
    .SYNOPSIS
        Read a stored DLP template row as the template object a compare or deploy takes.
    .DESCRIPTION
        A complete capture has the capture endpoint's indented JSON and a CompleteSnapshotHash column holding the SHA-256
        of those exact UTF-8 bytes. Older community imports could write arbitrary columns, but always stored compact JSON.
        The parsed policy receives CompleteSnapshot only after both checks pass.
    .PARAMETER Entity
        The templates table row.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Entity)

    $Json = $Entity.JSON
    $Template = ConvertFrom-Json -InputObject $Json -Depth 50 -NoEnumerate
    if ($Template -isnot [System.Management.Automation.PSCustomObject]) {
        Write-Error -Category InvalidData -Message 'Stored DLP template JSON must contain one policy object.'
        return
    }
    $Template.PSObject.Properties.Remove('CompleteSnapshot')
    $Hash = $Entity.CompleteSnapshotHash
    if ($Hash -is [string] -and $Hash.Length -eq 64 -and ($Json.StartsWith("{`n", [StringComparison]::Ordinal) -or $Json.StartsWith("{`r`n", [StringComparison]::Ordinal))) {
        $ExpectedHash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Json)))
        if ([StringComparer]::OrdinalIgnoreCase.Equals($Hash, $ExpectedHash)) {
            $Template.PSObject.Properties.Add([psnoteproperty]::new('CompleteSnapshot', $true))
        }
    }
    $Template
}
