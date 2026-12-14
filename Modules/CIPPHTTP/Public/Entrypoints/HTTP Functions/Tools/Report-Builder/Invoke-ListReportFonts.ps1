function Invoke-ListReportFonts {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Core.Read
    .SYNOPSIS
        List report fonts, download one face of a font, or list the Google Fonts catalogue
    .DESCRIPTION
        Without parameters, lists the font families added for PDF reports. With familyId and face,
        returns that face's font file, so a page can preview text in the font. With catalog=google,
        lists the families available on Google Fonts, most popular first, with each one's category and
        which of the regular, bold, italic and bold italic styles it has.

        Read-only and separate from ExecReportFont on purpose: choosing or previewing a font
        should not require the app-settings permission that uploading one does.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    # A font family's id. Omit to list every family.
    $FamilyId = [string]$Request.Query.familyId
    # With familyId, which face to return: regular, bold, italic or boldItalic.
    $Face = [string]$Request.Query.face
    # Set to google to list the Google Fonts catalogue instead. Cannot be combined with familyId or face.
    $Catalog = [string]$Request.Query.catalog

    if ($Catalog -and ($Catalog -ne 'google' -or $FamilyId -or $Face)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'catalog must be google, on its own without familyId or face.' } })
    }

    try {
        if ($Catalog -eq 'google') {
            # Rows in this table are removed by the cache table cleanup once they are a day old.
            $CacheTable = Get-CIPPTable -TableName 'cacheGoogleFonts'
            $Cached = Get-CIPPAzDataTableEntity @CacheTable -Filter "PartitionKey eq 'GoogleFonts' and RowKey eq 'Catalogue'"
            $CachedJson = $null
            if ($Cached.Data -and ([datetimeoffset]$Cached.Timestamp) -gt [datetimeoffset]::UtcNow.AddHours(-24)) {
                $CachedJson = "$($Cached.Data)"
            }

            $Rows = [System.Collections.Generic.List[object]]::new()
            if (-not $CachedJson) {
                try {
                    $Response = Invoke-WebRequest -Uri 'https://fonts.google.com/metadata/fonts' -UserAgent 'CIPP' -MaximumRedirection 0 -ErrorAction Stop
                    $Json = "$($Response.Content)"
                    # Google has prefixed this response with an anti-hijacking line before.
                    if ($Json.StartsWith(")]}'")) { $Json = $Json.Substring(4) }
                    $Catalogue = $Json | ConvertFrom-Json

                    $StyleKeys = [ordered]@{ regular = '400'; bold = '700'; italic = '400i'; boldItalic = '700i' }
                    foreach ($GoogleFamily in ($Catalogue.familyMetadataList | Sort-Object -Property popularity)) {
                        if (-not $GoogleFamily.fonts.'400') { continue }
                        $Styles = [System.Collections.Generic.List[string]]::new()
                        foreach ($Style in $StyleKeys.Keys) {
                            if ($GoogleFamily.fonts.($StyleKeys[$Style])) { $Styles.Add($Style) }
                        }
                        $Rows.Add([pscustomobject]@{
                                family   = "$($GoogleFamily.family)"
                                category = "$($GoogleFamily.category)"
                                styles   = @($Styles)
                            })
                    }
                    if ($Rows.Count -eq 0) { throw 'Google Fonts returned no font families.' }
                } catch {
                    if (-not $Cached.Data) { throw "CIPP could not reach Google Fonts. $($_.Exception.Message)" }
                    Write-LogMessage -API $APIName -tenant 'Global' -headers $Request.Headers -message "Google Fonts could not be reached, so the saved list of fonts was used: $($_.Exception.Message)" -Sev 'Warning'
                    $CachedJson = "$($Cached.Data)"
                }
            }

            if ($CachedJson) {
                $Results = @($CachedJson | ConvertFrom-Json)
            } else {
                $Results = @($Rows)
                try {
                    $CacheRow = @{
                        PartitionKey = 'GoogleFonts'
                        RowKey       = 'Catalogue'
                        Data         = [string]([CIPP.CippJson]::ToJson($Results, 5) ?? (ConvertTo-Json -InputObject $Results -Depth 5 -Compress))
                    }
                    Add-CIPPAzDataTableEntity @CacheTable -Entity $CacheRow -Force
                } catch {
                    Write-LogMessage -API $APIName -tenant 'Global' -headers $Request.Headers -message "The list of Google Fonts could not be saved: $($_.Exception.Message)" -Sev 'Warning'
                }
            }
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::OK; Body = @{ Results = $Results } })
        }

        $FontTable = Get-CIPPTable -TableName 'ReportFonts'

        if (-not $FamilyId -and -not $Face) {
            $FontRows = Get-CIPPAzDataTableEntity @FontTable -Filter "PartitionKey eq 'ReportFont'"
            $Families = [System.Collections.Generic.List[object]]::new()
            foreach ($Family in ($FontRows | Sort-Object -Property name)) {
                $Families.Add([pscustomobject]@{
                        id           = "$($Family.RowKey)"
                        name         = "$($Family.name)"
                        faces        = @("$($Family.faces)".Split(','))
                        totalBytes   = [int64]$Family.totalBytes
                        version      = "$($Family.version)"
                        source       = $Family.source ? "$($Family.source)" : 'Upload'
                        uploadedBy   = "$($Family.uploadedBy)"
                        uploadedDate = "$($Family.uploadedDate)"
                    })
            }
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::OK; Body = @{ Results = @($Families) } })
        }

        if (-not [guid]::TryParse($FamilyId, [ref][guid]::Empty) -or @('regular', 'bold', 'italic', 'boldItalic') -cnotcontains $Face) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'familyId must be a font family id and face one of regular, bold, italic or boldItalic.' } })
        }
        $Family = Get-CIPPAzDataTableEntity @FontTable -Filter "PartitionKey eq 'ReportFont' and RowKey eq '$FamilyId'"
        if (-not $Family -or "$($Family.faces)".Split(',') -cnotcontains $Face) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::NotFound; Body = @{ Results = 'That font face was not found.' } })
        }
        $Blob = New-CIPPAzStorageRequest -Service 'blob' -Resource "report-fonts/$FamilyId/$Face" -ErrorAction Stop
        $IsOpenType = $Blob.Length -ge 4 -and [System.Text.Encoding]::ASCII.GetString($Blob.Bytes, 0, 4) -eq 'OTTO'
        return ([HttpResponseContext]@{
                StatusCode  = [HttpStatusCode]::OK
                ContentType = $IsOpenType ? 'font/otf' : 'font/ttf'
                # A family's files never change under one version, which callers put in the URL.
                Headers     = @{ 'Cache-Control' = 'private, max-age=31536000, immutable' }
                Body        = $Blob.Bytes
            })
    } catch {
        Write-LogMessage -API $APIName -tenant 'Global' -headers $Request.Headers -message "Failed to read report fonts: $($_.Exception.Message)" -Sev 'Error'
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::InternalServerError; Body = @{ Results = "The report fonts could not be read: $($_.Exception.Message)" } })
    }
}
