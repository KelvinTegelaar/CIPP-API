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
