function Invoke-ListSiteRecycleBinSummary {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Sharepoint.SiteRecycleBin.Read
    .DESCRIPTION
        Aggregate recycle bin sizes for a site (counts + bytes by stage). Never returns
        item titles, leaf names, or paths — storage-report privacy ceiling.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $TenantFilter = $Request.Query.TenantFilter ?? $Request.Query.tenantFilter ?? $Request.Body.TenantFilter ?? $Request.Body.tenantFilter
    $SiteUrl = $Request.Query.SiteUrl ?? $Request.Body.SiteUrl
    $MaxItems = [int]($Request.Query.MaxItems ?? $Request.Body.MaxItems ?? 5000)
    if ($MaxItems -lt 1) { $MaxItems = 5000 }
    # Offset to resume from, taken from a previous call's Metadata.nextLink; each call sums only its own items.
    $Start = [Math]::Max(0, [int]($Request.Query.nextLink -as [int]))

    if ([string]::IsNullOrWhiteSpace($TenantFilter)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'tenantFilter is required.' } })
    }
    if ([string]::IsNullOrWhiteSpace($SiteUrl)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'SiteUrl is required.' } })
    }

    try {
        $RestContext = Resolve-CIPPSharePointRestContext -TenantFilter $TenantFilter -SiteUrl $SiteUrl
        $Scope = $RestContext.Scope
        $JsonAccept = $RestContext.Headers
        $BaseUri = $RestContext.BaseUri

        $FirstCount = [int64]0
        $FirstBytes = [int64]0
        $SecondCount = [int64]0
        $SecondBytes = [int64]0
        $Seen = 0
        $Capped = $false
        while ($true) {
            $Page = New-GraphGetRequest -uri "$BaseUri/site/RecycleBin?`$select=Id,Size,ItemState&`$top=500&`$skip=$($Start + $Seen)&`$orderby=DeletedDate desc" -tenantid $TenantFilter -scope $Scope -extraHeaders $JsonAccept -UseCertificate -AsApp $true -noPagination $true -SkipValueExtraction
            $Items = @()
            if ($null -ne $Page.value) {
                $Items = @($Page.value)
            } elseif ($Page -is [System.Array]) {
                $Items = @($Page)
            } elseif ($Page.PSObject.Properties.Name -contains 'Id') {
                $Items = @($Page)
            }

            foreach ($Item in $Items) {
                if ($Seen -ge $MaxItems) {
                    $Capped = $true
                    break
                }
                $Seen++
                $Size = 0
                try { $Size = [int64][double]$Item.Size } catch { $Size = 0 }
                $State = 0
                try { $State = [int]$Item.ItemState } catch { $State = 0 }
                if ($State -eq 2) {
                    $SecondCount++
                    $SecondBytes += $Size
                } else {
                    $FirstCount++
                    $FirstBytes += $Size
                }
            }

            if ($Capped -or $Items.Count -lt 500) { break }
        }

        $Body = [PSCustomObject]@{
            siteUrl          = $SiteUrl.TrimEnd('/')
            itemCount        = $FirstCount + $SecondCount
            totalBytes       = $FirstBytes + $SecondBytes
            firstStageCount  = $FirstCount
            firstStageBytes  = $FirstBytes
            secondStageCount = $SecondCount
            secondStageBytes = $SecondBytes
            capped           = $Capped
            scannedItems     = $Seen
        }
        $NextLink = if ($Capped) { [string]($Start + $Seen) }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Body = "Failed to summarize recycle bin for $($SiteUrl): $($ErrorMessage.NormalizedError)"
        Write-LogMessage -Headers $Request.Headers -API $APIName -tenant $TenantFilter -message $Body -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Body; Metadata = @{ nextLink = $NextLink } }
        })
}
