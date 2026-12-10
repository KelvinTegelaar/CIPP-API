function Get-CIPPBaselineRemoteDomainTemplateState {
    <#
    .SYNOPSIS
        Prepare hook for RemoteDomainTemplate: is this instance's remote domain deployed as the template describes.
    .DESCRIPTION
        One instance grades one template. The remote domain is found by DomainName, so a template for
        '*' grades the Default remote domain. Only settings the template carries are graded; the name is not.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        $TenantFilter
    )

    $Reference = $Item.Variables.remoteDomainTemplate
    $Reference = $Reference.value ?? $Reference
    if ([string]::IsNullOrWhiteSpace("$Reference")) { return @{ Current = $null; ConfigError = $true } }

    $Table = Get-CippTable -tablename 'templates'
    $SafeReference = ConvertTo-CIPPODataFilterValue -Value "$Reference"
    $Entity = @(Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'RemoteDomainTemplate' and RowKey eq '$SafeReference'")[0]
    $Body = try { [CIPP.CippJson]::ConvertFromJson($Entity.JSON, $null) } catch { $null }
    $DomainName = "$($Body.DomainName)".Trim()
    if (-not $DomainName) { return @{ Current = $null; ConfigError = $true } }

    $Domains = @(Get-CIPPBaselineCacheRows -TenantFilter $TenantFilter -Type 'ExoRemoteDomain')
    if ($Domains.Count -eq 0 -and -not (Test-CIPPBaselineCacheCollected -TenantFilter $TenantFilter -Type 'ExoRemoteDomain')) {
        return @{ Current = $null }
    }

    $Existing = $null
    foreach ($Domain in $Domains) {
        if ($Domain.DomainName -eq $DomainName) { $Existing = $Domain; break }
    }

    $Expected = [ordered]@{ deployed = $true }
    $Current = [ordered]@{ deployed = [bool]$Existing }
    if ($Existing) {
        foreach ($Field in @('AllowedOOFType', 'AutoReplyEnabled', 'AutoForwardEnabled', 'DeliveryReportEnabled', 'NDREnabled', 'MeetingForwardNotificationEnabled', 'TNEFEnabled', 'CharacterSet', 'NonMimeCharacterSet')) {
            if ($null -eq $Body.PSObject.Properties[$Field]) { continue }
            # Compared as lower-case text: null, blank and 'null' all mean unset, and a flag may be stored as text.
            $TemplateValue = "$($Body.$Field)".Trim().ToLower()
            if ($TemplateValue -eq 'null') { $TemplateValue = '' }
            if ($TemplateValue -eq '' -and $Field -notin @('TNEFEnabled', 'CharacterSet', 'NonMimeCharacterSet')) { continue }
            $Expected[$Field] = $TemplateValue
            $Current[$Field] = "$($Existing.$Field)".Trim().ToLower()
        }
    }
    # Carried for the executor, not graded.
    $Current['templateBody'] = $Body

    @{
        Expected = [PSCustomObject]$Expected
        Current  = [PSCustomObject]$Current
    }
}
