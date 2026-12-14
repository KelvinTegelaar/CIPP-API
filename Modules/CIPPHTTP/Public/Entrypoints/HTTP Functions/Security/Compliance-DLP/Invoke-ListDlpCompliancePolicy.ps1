Function Invoke-ListDlpCompliancePolicy {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.DlpCompliancePolicy.Read
    .DESCRIPTION
        Lists Data Loss Prevention (DLP) compliance policies and their associated rules from the Security & Compliance Center.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter

    $LocationLabels = [ordered]@{
        ExchangeLocation             = 'Exchange'
        SharePointLocation           = 'SharePoint'
        OneDriveLocation             = 'OneDrive'
        TeamsLocation                = 'Teams'
        EndpointDlpLocation          = 'Devices'
        OnPremisesScannerDlpLocation = 'On-premises scanner'
        ThirdPartyAppDlpLocation     = 'Third-party apps'
        PowerBIDlpLocation           = 'Power BI'
    }

    try {
        $Policies = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpCompliancePolicy' -cmdParams @{ IncludeExtendedProperties = $true } -Compliance -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
        $Rules = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-DlpComplianceRule' -Compliance -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
        $RulesByPolicy = @{}
        foreach ($Rule in @($Rules)) {
            $Parent = [string]$Rule.ParentPolicyName
            if (-not $RulesByPolicy.ContainsKey($Parent)) { $RulesByPolicy[$Parent] = [System.Collections.Generic.List[object]]::new() }
            $RulesByPolicy[$Parent].Add($Rule)
        }
        $GraphRequest = $Policies | Select-Object *,
            @{l = 'AssociatedRules'; e = { @(if ($RulesByPolicy.ContainsKey([string]$_.Name)) { $RulesByPolicy[[string]$_.Name] }) } },
            @{l = 'RuleCount'; e = { @(if ($RulesByPolicy.ContainsKey([string]$_.Name)) { $RulesByPolicy[[string]$_.Name] }).Count } }
        $CopilotLocationNames = (Get-CIPPDlpComplianceFieldList).CopilotLocationNames
        foreach ($Row in $GraphRequest) {
            $Scope = [System.Collections.Generic.List[string]]::new()
            foreach ($Field in $LocationLabels.Keys) {
                foreach ($Value in @($Row.$Field)) { if ($Value) { $Scope.Add($LocationLabels[$Field]); break } }
            }
            if ($Row.Locations -and $Row.Locations -ne '[]') {
                foreach ($Entry in @([CIPP.CippJson]::ConvertFromJson($Row.Locations))) {
                    $Label = if ([string]$Entry.Location -in $CopilotLocationNames) { 'Microsoft 365 Copilot' } else { [string]($Entry.LocationDisplayName ?? $Entry.Location) }
                    if ($Label -and -not $Scope.Contains($Label)) { $Scope.Add($Label) }
                }
            }
            $Row.PSObject.Properties.Add([psnoteproperty]::new('ScopedLocations', $Scope -join ', '))
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = [HttpStatusCode]::InternalServerError
        $GraphRequest = $ErrorMessage
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($GraphRequest)
        })

}
