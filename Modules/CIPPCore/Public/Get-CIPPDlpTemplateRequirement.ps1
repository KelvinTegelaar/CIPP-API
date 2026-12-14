function Get-CIPPDlpTemplateRequirement {
    <#
    .SYNOPSIS
        The service plans Microsoft's licence terms require for a DLP template's Teams and device locations.
    .DESCRIPTION
        A Teams location needs COMMUNICATIONS_DLP and a device location MICROSOFTENDPOINTDLP. A location counts when the
        deploy would send it (an entry that is not blank), so a %variable% is a location. Returns one capability group per
        location, all required, in the shape a baseline prepare hook returns as RequiredCapabilities.
    .PARAMETER Template
        The DLP template object.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Template)

    $Required = [System.Collections.Generic.List[object]]::new()
    foreach ($Location in @(@('TeamsLocation', 'COMMUNICATIONS_DLP'), @('EndpointDlpLocation', 'MICROSOFTENDPOINTDLP'))) {
        foreach ($Entry in @($Template.($Location[0]))) {
            $Value = if ($Entry -is [string]) { $Entry } elseif ($Entry.Name) { $Entry.Name } elseif ($Entry.PrimarySmtpAddress) { $Entry.PrimarySmtpAddress } else { $Entry.DisplayName }
            if (-not [string]::IsNullOrWhiteSpace($Value)) { $Required.Add(@($Location[1])); break }
        }
    }
    , $Required
}
