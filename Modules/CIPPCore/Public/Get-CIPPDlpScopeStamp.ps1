function Get-CIPPDlpScopeStamp {
    <#
    .SYNOPSIS
        The mark a capture gives a DLP template whose Teams and device users and groups it stored by address.
    .DESCRIPTION
        The SHA-256 of the template's Teams and device lists, as they are stored. A capture saves it as
        ScopeByAddressHash; the compare and the deploy read those lists by address only while it still equals this value,
        so a template saved before, or with a list changed after the capture, is read as Purview shows the lists.
        Returns nothing when the template holds no such list, or when a list is neither All alone nor names that each
        hold an @.
    .PARAMETER Template
        The template, or the policy parameters a capture is about to store.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Template)

    $Lines = [System.Collections.Generic.List[string]]::new()
    foreach ($Location in (Get-CIPPDlpComplianceFieldList).BindingWorkloads.Keys) {
        foreach ($Field in @($Location, "$($Location)Exception")) {
            $Names = @(foreach ($Name in @($Template.$Field)) { if ($null -ne $Name) { [string]$Name } })
            if ($Names.Count -eq 0) { continue }
            $ByAddress = ($Names.Count -eq 1 -and $Names[0] -ceq 'All') -or @(foreach ($Name in $Names) { if (-not $Name.Contains('@')) { $Name } }).Count -eq 0
            if (-not $ByAddress) { return }
            $Lines.Add("$Field=" + (@(foreach ($Name in $Names) { "$($Name.Length):$Name" }) -join ','))
        }
    }
    if ($Lines.Count -eq 0) { return }
    [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Lines -join "`n"))).ToLowerInvariant()
}
