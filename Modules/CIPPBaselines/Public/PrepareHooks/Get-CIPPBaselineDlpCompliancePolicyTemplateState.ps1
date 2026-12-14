function Get-CIPPBaselineDlpCompliancePolicyTemplateState {
    <#
    .SYNOPSIS
        Prepare hook for DlpCompliancePolicyTemplate: this instance's DLP policy sync state.
    .DESCRIPTION
        One instance grades ONE template (instanceIdentity), resolved from the
        DlpCompliancePolicyTemplate partition. Compare-CIPPDlpCompliancePolicy diffs the
        template against the live policy and its rules field by field through the same
        normalization the deploy path uses, so a policy deployed from the template
        collapses to InSync.

        Missing, Drift and PendingDeletion are non-compliant. The comparison determines
        when deploying the template can fix the drift. The graded list carries the name,
        state and differing Scope/Field pairs. The executor receives the full template.
        A template with a Teams or device location returns the service plans Microsoft's
        licence terms require for it as RequiredCapabilities.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Item,
        $TenantFilter
    )

    $Reference = $Item.Variables.dlpCompliancePolicyTemplate
    if ($Reference -is [System.Management.Automation.PSCustomObject] -and $Reference.PSObject.Properties.Name -contains 'value') { $Reference = $Reference.value }
    if ([string]::IsNullOrWhiteSpace("$Reference")) { return @{ Current = $null; ConfigError = $true } }

    $Table = Get-CippTable -tablename 'templates'
    $SafeReference = ConvertTo-CIPPODataFilterValue -Value "$Reference"
    $Entity = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'DlpCompliancePolicyTemplate' and RowKey eq '$SafeReference'" | Select-Object -First 1
    $Template = $(if ($Entity -and -not [string]::IsNullOrWhiteSpace($Entity.JSON)) { try { ConvertFrom-CIPPDlpTemplateEntity -Entity $Entity -ErrorAction Stop } catch { $null } })
    if (-not $Template) { return @{ Current = $null; ConfigError = $true } }
    $RequiredCapabilities = Get-CIPPDlpTemplateRequirement -Template $Template

    $Comparison = try {
        Compare-CIPPDlpCompliancePolicy -TenantFilter $TenantFilter -Template $Template -ErrorAction Stop
    } catch {
        return @{ Current = $null; NoDataReason = "Could not compare DLP policy '$($Template.Name ?? $Template.name)': $($_.Exception.Message)"; RequiredCapabilities = $RequiredCapabilities }
    }
    if (-not $Comparison) { return @{ Current = $null; RequiredCapabilities = $RequiredCapabilities } }

    $NonCompliant = @(if ("$($Comparison.State)" -ne 'InSync') {
            [PSCustomObject]@{
                Name   = "$($Comparison.Name)"
                State  = "$($Comparison.State)"
                Fields = @($Comparison.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" })
            }
        })
    $Remediable = @(if ($Comparison.Remediable) { $Template })

    $Current = [PSCustomObject]@{ nonCompliantDlpPolicies = @($NonCompliant) }
    # Carried for the executor, not graded.
    $Current | Add-Member -NotePropertyName 'remediableTemplates' -NotePropertyValue @($Remediable)

    @{
        Expected             = [PSCustomObject]@{ nonCompliantDlpPolicies = @() }
        Current              = $Current
        RequiredCapabilities = $RequiredCapabilities
    }
}
