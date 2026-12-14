function Get-CippBaselineReportTemplateLookup {
    <#
    .SYNOPSIS
        The stored CA/Intune templates keyed by template id, as Build-CippBaselineWhatIfReportTree's resolvers.
    .DESCRIPTION
        Standards not checked yet and simulated baselines carry only a template id, so the stored template
        supplies the policy content. Ordinal keys, as the client's lookup objects are: an @{} literal would
        match an id of another case.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param()

    $CaByGuid = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    $IntuneByGuid = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    $TemplatesTable = Get-CippTable -tablename 'templates'
    foreach ($Template in @(Get-CIPPAzDataTableEntity @TemplatesTable -Filter "PartitionKey eq 'CATemplate'")) {
        try {
            $Content = $Template.JSON | ConvertFrom-Json -Depth 100 -ErrorAction Stop
            $CaByGuid["$($Template.RowKey)"] = $Content
            if ($Template.GUID) { $CaByGuid["$($Template.GUID)"] = $Content }
        } catch {
            Write-Information "Baseline report: skipped unreadable CA template $($Template.RowKey): $($_.Exception.Message)"
        }
    }
    foreach ($Template in @(Get-CIPPAzDataTableEntity @TemplatesTable -Filter "PartitionKey eq 'IntuneTemplate'")) {
        try {
            # Stored Intune templates name the policy in 'Displayname'.
            $IntuneByGuid["$($Template.RowKey)"] = @{ displayName = ($Template.JSON | ConvertFrom-Json -Depth 100 -ErrorAction Stop).Displayname }
        } catch {
            Write-Information "Baseline report: skipped unreadable Intune template $($Template.RowKey): $($_.Exception.Message)"
        }
    }
    @{ caByGuid = $CaByGuid; intuneByGuid = $IntuneByGuid }
}
