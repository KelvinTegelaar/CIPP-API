function Invoke-ExecPreviewBrandingReportPdf {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.AppSettings.Read
    .DESCRIPTION
        Renders a sample report against a branding configuration - normally the unsaved state of the
        branding editor - and returns it as application/pdf bytes, so a colour, logo, cover, footer or
        watermark can be judged on every page of a real report before it is saved. Each report type has
        a fixed sample of the data its builder needs (Config/ReportSamples/<type>.json); nothing is read
        from a tenant.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $TriggerMetadata.FunctionName

    $ReportNames = @{
        executive = 'Executive Summary'; reportBuilder = 'Quarterly Security Review'; shadowAI = 'Shadow AI Report'
        bec = 'BEC Analysis Report'; becSummary = 'BEC Executive Summary'; nhi = 'NHI Compromise Report'; nhiSummary = 'NHI Executive Summary'; sharing = 'Sharing Report'; permissions = 'Permissions Report'; mailFlow = 'Mail Flow Report'
        storage = 'Storage Report'
        licensing = 'Licensing Report'
        baseline = 'Security Baseline Report'
        domain = 'Domain Security Assessment'
    }
    # Report types that reuse another type's sample file (a C-suite summary is the same investigation as
    # the full report, rendered from the same sample, just a shorter variant).
    $SampleAliases = @{ becSummary = 'bec'; nhiSummary = 'nhi' }

    try {
        # Which report to preview: executive, reportBuilder, shadowAI, bec, becSummary, nhi, nhiSummary, sharing, permissions, mailFlow, storage, licensing, baseline or domain.
        $ReportType = [string]($Request.Body.reportType ?? 'executive')
        if (-not $ReportNames.ContainsKey($ReportType)) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = "Unknown report type '$ReportType'. Use one of: $($ReportNames.Keys -join ', ')." })
        }
        $SampleType = if ($SampleAliases.ContainsKey($ReportType)) { $SampleAliases[$ReportType] } else { $ReportType }
        $Sample = Get-Content (Join-Path $env:CIPPRootPath "Config\ReportSamples\$SampleType.json") -Raw | ConvertFrom-Json -AsHashtable
        # The branding to render against, in the shape Get-CIPPBrandingSettings returns: colours (flat or
        # under roleColours), a data-URL logo and cover or a coverStock path, footer, watermark and
        # tenantLabel. Omitted -> the saved branding settings.
        $Branding = $Request.Body.branding
        # The sample tenant, named the way the branding under edit would name a real one.
        $TenantName = switch ([string]$Branding.tenantLabel) {
            'domain' { 'contoso.onmicrosoft.com' }
            'name' { 'Contoso Ltd (sample data)' }
            default { 'Contoso (sample data)' }
        }
        $DateFormat = Get-CippReportDateFormat -Branding ($Branding ?? (Get-CIPPBrandingSettings))
        # Samples hold ISO dates so the preview follows the date format under edit.
        $TrendPoints = switch ($SampleType) {
            'executive' {
                foreach ($Device in $Sample.Devices) { $Device.lastSync = Format-CippReportDate -Date ([datetime]$Device.lastSync) -Style Medium -DateFormat $DateFormat }
                $Sample.SecureScore.trend
            }
            'reportBuilder' { foreach ($Block in $Sample.blocks) { if ($Block['chartKind'] -eq 'trend') { $Block.chartData } } }
        }
        foreach ($Point in $TrendPoints) { $Point.label = Format-CippReportDate -Date ([datetime]$Point.label) -Style MonthDay -DateFormat $DateFormat }
        $Data = @{ TenantName = $TenantName; DateFormat = $DateFormat } + $Sample
        $Report = switch ($ReportType) {
            'reportBuilder' { @{ Blocks = @($Sample.blocks); Variables = @{} } }
            'shadowAI' { Build-CippShadowAIReportTree -Data $Data }
            'bec' { Build-CippBecReportTree -UserData $Sample.userData -BecData $Sample.becData -TenantName $TenantName -Variant full -DateFormat $DateFormat }
            'becSummary' { Build-CippBecReportTree -UserData $Sample.userData -BecData $Sample.becData -TenantName $TenantName -Variant summary -DateFormat $DateFormat }
            'nhi' { Build-CippNhiReportTree -NhiData $Sample.nhiData -Containment $Sample.containment -TenantName $TenantName -DateFormat $DateFormat }
            'nhiSummary' { Build-CippNhiReportTree -NhiData $Sample.nhiData -Containment $Sample.containment -TenantName $TenantName -Variant summary -DateFormat $DateFormat }
            'sharing' { Build-CippSharingReportTree -Data $Data }
            'permissions' { Build-CippPermissionsReportTree -Data $Data }
            'mailFlow' { Build-CippMailFlowReportTree -Data $Data }
            'storage' { Build-CippStorageReportTree -Data $Data }
            'licensing' { Build-CippLicenseReportTree -Data $Data }
            'baseline' { Build-CippBaselineWhatIfReportTree -Data $Data }
            'domain' { Build-CippDomainReportTree -Data $Data }
            default { Build-CippExecutiveReportTree -Data $Data }
        }

        # Optional: the tenant whose %variables% (%cippurl%, custom variables) resolve in the footer and cover.
        $TenantFilter = [string]$Request.Body.tenantFilter
        $Bytes = ConvertTo-CippReportPdf -Blocks $Report.Blocks -Variables $Report.Variables -Branding $Branding -TenantName $TenantName -TenantFilter $TenantFilter -ReportName $ReportNames[$ReportType]

        return ([HttpResponseContext]@{
                StatusCode  = [HttpStatusCode]::OK
                ContentType = 'application/pdf'
                Headers     = @{ 'Content-Disposition' = 'inline; filename="Branding_Preview.pdf"' }
                Body        = $Bytes
            })
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -Headers $Request.Headers -API $APIName -message "Failed to render the branding preview: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::InternalServerError; Body = "Error: $($ErrorMessage.NormalizedError)" })
    }
}
