function Get-CIPPIntuneTemplateForTenant {
    <#
    .FUNCTIONALITY
        Internal
    .SYNOPSIS
        Loads a stored Intune template, prepared the way the IntuneTemplate standard deploys it to a tenant
    .DESCRIPTION
        Returns $null when the template does not exist. With a tenant the template goes through nesting
        repair, reusable settings sync, text replacement and the per-type preparation deployment applies,
        so a comparison made from the result matches what would be sent to that tenant.
    .PARAMETER SkipReusableSync
        Skips the reusable settings lookup, for a caller that only needs the template's identity and type.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TemplateGuid,
        [string]$TenantFilter,
        [string]$Label = 'Intune template',
        [switch]$SkipReusableSync
    )

    $Table = Get-CippTable -tablename 'templates'
    # The picker surfaces the GUID column while the engine keys on RowKey. CIPP writes both
    # to the same value, but a template re-synced by an older release can carry a JSON GUID
    # that differs from its RowKey - accept either rather than calling a present template missing.
    $SafeGuid = ConvertTo-CIPPODataFilterValue -Value $TemplateGuid -Type String
    $TemplateEntity = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'IntuneTemplate' and (RowKey eq '$SafeGuid' or GUID eq '$SafeGuid')" | Select-Object -First 1
    if (-not $TemplateEntity) { return $null }

    $JSONData = $TemplateEntity.JSON | ConvertFrom-Json -Depth 100
    $JSONData = Repair-CIPPIntuneTemplateNesting -Template $JSONData -Table $Table
    $RawJSON = $JSONData.RAWJson

    if ($TenantFilter) {
        if (-not $SkipReusableSync) {
            try {
                $ReusableSync = Sync-CIPPReusablePolicySettings -TemplateInfo $JSONData -Tenant $TenantFilter -ReadOnly -ErrorAction Stop
                if ($ReusableSync.RawJSON) {
                    $RawJSON = $ReusableSync.RawJSON
                }
            } catch {
                Write-Warning "$Label : Failed to sync reusable policy settings - $($_.Exception.Message)"
            }
        }
        $RawJSON = Get-CIPPTextReplacement -Text $RawJSON -TenantFilter $TenantFilter -EscapeForJson
    }

    $TemplateType = Get-CIPPIntuneTemplateType -Type $JSONData.Type -RawJson $RawJSON
    $Object = $RawJSON | ConvertFrom-Json -Depth 100

    if ($TenantFilter -and $TemplateType) {
        # Identity comes from the template's columns for the types deployment writes them onto,
        # and a Catalog policy loses the settings this tenant cannot hold, because deployment
        # drops those before sending it.
        $Object = Merge-CIPPIntuneTemplateIdentity -Policy $Object -TemplateType $TemplateType -DisplayName $JSONData.Displayname -Description $JSONData.Description
        if ($TemplateType -eq 'Catalog') {
            try {
                $Object = Select-CIPPIntuneAvailableSetting -Policy $Object -TenantFilter $TenantFilter
            } catch {
                Write-Warning "$Label : Could not resolve available settings, comparing against the full template - $($_.Exception.Message)"
            }
        }
        if ($TemplateType -eq 'Admin') {
            # Imported ADMX settings bind to per-tenant definition ids; compare against the
            # binds deployment would write to this tenant.
            try {
                $Object = Resolve-CIPPIntuneAdminTemplateBinding -RawJSON (ConvertTo-Json -InputObject $Object -Depth 100 -Compress) -TenantFilter $TenantFilter -DisplayName $JSONData.Displayname | ConvertFrom-Json -Depth 100
            } catch {
                Write-Warning "$Label : Could not resolve the administrative template settings in this tenant, comparing against the stored template - $($_.Exception.Message)"
            }
        }
    }

    return @{
        Object       = $Object
        TemplateType = $TemplateType
        DisplayName  = $JSONData.Displayname
        # The name this template's policy is deployed under, which is not always the
        # Displayname - Catalog and the update profiles are named from their payload.
        PolicyName   = if ($TemplateType) {
            Get-CIPPIntunePolicyName -TemplateType $TemplateType -RawJSON $RawJSON -DisplayName $JSONData.Displayname
        } else {
            $JSONData.Displayname
        }
    }
}
