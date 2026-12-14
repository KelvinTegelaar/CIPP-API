function Invoke-ExecDeleteRecycleBinItems {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Sharepoint.SiteRecycleBin.ReadWrite
    .DESCRIPTION
        Permanently deletes one or more items from a SharePoint site's recycle bin via the SharePoint
        REST API DeleteByIds method with certificate authentication.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Body.tenantFilter
    $SiteUrl = $Request.Body.SiteUrl

    if (-not $SiteUrl) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ 'Results' = 'SiteUrl is required.' } })
    }
    if (-not $Request.Body.Ids) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ 'Results' = 'No recycle bin items were selected.' } })
    }
    # Recycle bin item ids to permanently delete
    $Ids = [string[]]$Request.Body.Ids
    $Guid = [guid]::Empty
    foreach ($Id in $Ids) {
        if (-not [guid]::TryParse($Id, [ref]$Guid)) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ 'Results' = "'$Id' is not a valid recycle bin item id." } })
        }
    }

    try {
        $RestContext = Resolve-CIPPSharePointRestContext -TenantFilter $TenantFilter -SiteUrl $SiteUrl
        $DeleteBody = ConvertTo-Json -Compress -Depth 5 -InputObject @{ ids = @($Ids) }
        $null = New-GraphPostRequest -uri "$($RestContext.BaseUri)/site/RecycleBin/DeleteByIds" -tenantid $TenantFilter -scope $RestContext.Scope -type POST -body $DeleteBody -contentType 'application/json;odata=nometadata' -AddedHeaders $RestContext.Headers -UseCertificate -AsApp $true

        $Results = "Permanently deleted $($Ids.Count) item(s) from the recycle bin of $SiteUrl."
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Results -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Results = "Failed to delete recycle bin items on $($SiteUrl): $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Headers -API $APIName -tenant $TenantFilter -message $Results -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ 'Results' = $Results }
        })
}
