function Get-CIPPBaselineDetectCADriftState {
    <#
    .SYNOPSIS
        Prepare hook for the DetectConditionalAccessDrift standard: flags admin-created CA policies.
    .DESCRIPTION
        Builds the MANAGED set - the display names of every Conditional Access template
        any baseline applies to this tenant (across ALL baselines), plus the names other
        standards in those baselines declare in driftManagedNames for the policies they
        create themselves (the compliant network policy) - and compares it against the
        tenant's live CA policy cache. Every live policy whose display name matches no
        managed name is drift: one label-keyed diff per policy, so
        operators accept or deny-delete each rogue policy individually through per-path
        triage. Matching is by display name, case-insensitive, after tenant-token
        replacement. Report-only by design: no remediate executor.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param($Item, $TenantFilter)

    $ManagedNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    # The template store is read ONCE and indexed under every key a config may reference:
    # RowKey, the GUID column, and the payload displayName - the legacy reference form that
    # both the CA prepare and the CATemplate executor still honour. Resolving fewer keys here
    # than the deploy path does would leave a policy a baseline actively manages outside the
    # managed set, flag it as unmanaged, and let a deny-delete verdict delete it out from
    # under that baseline on the next run.
    $TemplatesTable = Get-CippTable -tablename 'templates'
    $TemplateNames = @{}
    foreach ($TemplateRow in @(try { Get-CIPPAzDataTableEntity @TemplatesTable -Filter "PartitionKey eq 'CATemplate'" } catch { @() })) {
        $TemplateName = "$(try { ($TemplateRow.JSON | ConvertFrom-Json -Depth 100).displayName } catch { $null })"
        if (-not $TemplateName) { continue }
        foreach ($Key in @("$($TemplateRow.RowKey)", "$($TemplateRow.GUID)", $TemplateName)) {
            if ($Key -and -not $TemplateNames.ContainsKey($Key)) { $TemplateNames[$Key] = $TemplateName }
        }
    }
    $WorkItems = @(try { Get-CIPPBaselineWorkItems -TenantFilter $TenantFilter } catch { @() })
    $Unwrap = { param($Value) if ($Value -is [System.Management.Automation.PSCustomObject] -and $null -ne $Value.value) { $Value.value } else { $Value } }
    foreach ($WorkItem in ($WorkItems | Where-Object { $_.BaseName -eq 'ConditionalAccessTemplate' })) {
        $TemplateRef = "$(& $Unwrap $WorkItem.Variables.caTemplate)"
        if (-not $TemplateRef) { continue }
        $TemplateName = $TemplateNames[$TemplateRef]
        if (-not $TemplateName) { continue }
        $Resolved = $(try { Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $TemplateName } catch { $TemplateName })
        $null = $ManagedNames.Add("$Resolved")
    }
    # Standards that create a CA policy without a template (GlobalSecureAccessCompliantNetwork)
    # declare its name in driftManagedNames: a literal, or "%variable%" for an operator-chosen
    # name, which falls back to the variable's default for baselines saved before it existed.
    foreach ($WorkItem in $WorkItems) {
        if ($WorkItem.BaseName -eq 'ConditionalAccessTemplate') { continue }
        $Definition = Get-CIPPBaselineDefinition -Name $WorkItem.BaseName
        foreach ($Declared in @($Definition.driftManagedNames)) {
            $Name = "$Declared"
            if ($Name -match '^%([A-Za-z0-9_]+)%$') {
                $VariableName = $Matches[1]
                $Name = "$(& $Unwrap $WorkItem.Variables.$VariableName)"
                if (-not $Name) { $Name = "$($Definition.variables.$VariableName.default)" }
            }
            if (-not $Name) { continue }
            $null = $ManagedNames.Add($Name)
            $null = $ManagedNames.Add("$(try { Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $Name } catch { $Name })")
        }
    }

    # Vacation Mode travel policies are created and removed by CIPP; the removal task holds the name.
    $TaskTable = Get-CippTable -tablename 'ScheduledTasks'
    $TravelTasks = @(try { Get-CIPPAzDataTableEntity @TaskTable -Filter "PartitionKey eq 'ScheduledTask' and Command eq 'Remove-CIPPTravelPolicy'" -Property 'PartitionKey', 'RowKey', 'Tenant', 'Parameters' } catch { @() })
    if ($TravelTasks.Count -gt 0) {
        $Tenant = $(try { @(Get-Tenants -TenantFilter $TenantFilter)[0] } catch { $null })
        $TenantKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Key in @($TenantFilter, $Tenant.customerId, $Tenant.defaultDomainName, $Tenant.initialDomainName)) {
            if ($Key) { $null = $TenantKeys.Add("$Key") }
        }
        foreach ($Task in $TravelTasks) {
            if (-not $TenantKeys.Contains("$($Task.Tenant)")) { continue }
            $TravelPolicyName = "$(try { ($Task.Parameters | ConvertFrom-Json).PolicyName } catch { $null })"
            if ($TravelPolicyName) { $null = $ManagedNames.Add($TravelPolicyName) }
        }
    }

    # SharePoint CREATES '[SharePoint admin center]...' CA policies itself when the
    # unmanaged-device access standards turn on app-enforced restrictions (SPO/OWA
    # ConditionalAccessPolicy). Those policies match no template by definition - they are a
    # managed SIDE-EFFECT, not admin drift, whenever one of those standards applies to
    # this tenant. Without a creating standard they stay flagged: then somebody clicked
    # the admin center by hand.
    $SharePointAccessStandards = @('unmanagedSync', 'OWAAttachmentRestrictions')
    $SharePointAccessManaged = @($WorkItems.Where({ $_.BaseName -in $SharePointAccessStandards })).Count -gt 0

    $CacheMeta = $(try { Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'ConditionalAccessPolicies' -CountsOnly } catch { $null })
    if ($null -eq $CacheMeta) {
        # Never collected: the engine's collector-on-miss / No Data semantics take over.
        return @{ Expected = [PSCustomObject]@{}; Current = $null }
    }

    $Expected = [PSCustomObject]@{}
    $Current = [PSCustomObject]@{}
    $Policies = @(@($(try { New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'ConditionalAccessPolicies' } catch { $null })).Where({ $_ }))
    foreach ($Policy in $Policies) {
        $PolicyName = "$($Policy.displayName)"
        if (-not $PolicyName) { continue }
        if ($ManagedNames.Contains($PolicyName)) { continue }
        if ($SharePointAccessManaged -and $PolicyName.StartsWith('[SharePoint admin center]')) { continue }
        $Expected.PSObject.Properties.Remove($PolicyName); $Expected.PSObject.Properties.Add([psnoteproperty]::new($PolicyName, $null))
        $Current.PSObject.Properties.Remove($PolicyName); $Current.PSObject.Properties.Add([psnoteproperty]::new($PolicyName, ([PSCustomObject]@{
                state  = "$($Policy.state)"
                id     = "$($Policy.id)"
                status = 'Not covered by any baseline template'
            })))
    }

    return @{ Expected = $Expected; Current = $Current }
}
