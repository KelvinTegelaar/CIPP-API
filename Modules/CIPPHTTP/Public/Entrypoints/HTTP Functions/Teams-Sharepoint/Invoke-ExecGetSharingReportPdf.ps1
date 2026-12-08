function Invoke-ExecGetSharingReportPdf {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Sharepoint.Site.Read
    .DESCRIPTION
        Server-renders the SharePoint & OneDrive Sharing report as application/pdf bytes. Gathers the same
        shaped data the Sharing page uses (ListSharePointSharing, from the CIPP reporting cache), composes
        it through the shared CIPPSharp component kit (Build-CippSharingReportTree) and returns the finished
        PDF - the server-side replacement for the client react-pdf SharingReportButton.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $TriggerMetadata.FunctionName

    try {
        $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
        if ([string]::IsNullOrWhiteSpace($TenantFilter)) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = 'A tenantFilter is required' })
        }
        $BrandingPresetId = [string]($Request.Body.brandingPresetId ?? $Request.Query.brandingPresetId)
        $TenantName = Get-CippReportTenantName -TenantFilter $TenantFilter -BrandingPresetId $BrandingPresetId

        # The same shaped data the Sharing page reads (from the reporting cache; no live Graph enumeration).
        $Raw = Get-CIPPSharePointSharingReport -TenantFilter $TenantFilter
        $Report = Build-CippSharingReportTree -Data @{
            TenantName    = $TenantName
            DateFormat    = Get-CippReportDateFormat -BrandingPresetId $BrandingPresetId
            summary       = $Raw.summary
            links         = $Raw.links
            topRecipients = $Raw.topRecipients
            topLibraries  = $Raw.topLibraries
        }

        $Bytes = ConvertTo-CippReportPdf -Blocks $Report.Blocks -Variables $Report.Variables -TenantName $TenantName -TenantFilter $TenantFilter -ReportName 'Sharing Report' -BrandingPresetId $BrandingPresetId
        $FileName = ConvertTo-CippReportFileName -Name "Sharing_Report_$TenantFilter" -Extension 'pdf'
        return ([HttpResponseContext]@{
                StatusCode  = [HttpStatusCode]::OK
                ContentType = 'application/pdf'
                Headers     = @{ 'Content-Disposition' = "inline; filename=`"$FileName`"" }
                Body        = $Bytes
            })
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -Headers $Request.Headers -API $APIName -message "Failed to render Sharing report: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::InternalServerError; Body = "Error: $($ErrorMessage.NormalizedError)" })
    }
}
