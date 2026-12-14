function New-CIPPBecEvidencePackage {
    <#
    .SYNOPSIS
        Builds the evidence package (ZIP) for a BEC run.
    .DESCRIPTION
        Collates everything CIPP holds about a case into one ZIP: the results payload as JSON, one
        CSV per finding set, the score, the containment history, every logbook line stamped with the
        case id, and the full and C-suite-summary report PDFs rendered server-side. Nothing is stored:
        the ZIP is returned to the caller to hand to the browser. Everything inside is metadata the run
        already collected; passwords were redacted before they were stored and are scrubbed from the
        logbook copy again here.
    .PARAMETER TenantFilter
        Tenant default domain name.
    .PARAMETER CaseId
        The run to package.
    .PARAMETER Headers
        CIPP request headers, for logging.
    .PARAMETER APIName
        Logging API name.
    .PARAMETER Kind
        BEC, or NHI for a non-human identity case: its own finding sets and its own report PDFs.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$TenantFilter,
        [Parameter(Mandatory = $true)][string]$CaseId,
        $Headers,
        [string]$APIName = 'BECEvidenceExport',
        [ValidateSet('BEC', 'NHI')][string]$Kind = 'BEC'
    )

    $Run = Get-CIPPBecReport -Kind $Kind -TenantFilter $TenantFilter -CaseId $CaseId -IncludeResults
    if (-not $Run) { throw "$Kind run $CaseId was not found for $TenantFilter" }
    if ($Run.Status -ne 'Completed') { throw "$Kind run $CaseId is $($Run.Status); only completed runs can be exported" }
    $Results = $Run.Results
    $GeneratedUtc = (Get-Date).ToUniversalTime()
    $Utf8 = [System.Text.UTF8Encoding]::new($false)

    # Flatten a row for CSV: arrays join, nested objects become compact JSON.
    $Flatten = {
        param($Row)
        $Out = [ordered]@{}
        foreach ($Property in $Row.PSObject.Properties) {
            $Value = $Property.Value
            $Out[$Property.Name] = if ($null -eq $Value) { '' }
            elseif ($Value -is [string] -or $Value -is [ValueType]) { $Value }
            elseif ($Value -is [System.Collections.IEnumerable]) { @($Value | ForEach-Object { if ($_ -is [string] -or $_ -is [ValueType]) { $_ } else { ConvertTo-Json -InputObject $_ -Compress -Depth 5 } }) -join '; ' }
            else { ConvertTo-Json -InputObject $Value -Compress -Depth 5 }
        }
        [pscustomobject]$Out
    }

    $Files = [ordered]@{}
    # the package is about this tenant and may go to its customer: never the names of other tenants
    if ($Kind -eq 'NHI' -and $Results.PSObject.Properties['OtherTenants']) { $Results.PSObject.Properties.Remove('OtherTenants') }
    $Files['results.json'] = $Utf8.GetBytes((ConvertTo-Json -InputObject $Results -Depth 20))
    $CsvSections = if ($Kind -eq 'NHI') {
        @('Owners', 'AppRoleAssignments', 'DelegatedGrants', 'DirectoryRoles', 'RiskDetections', 'Changes', 'Consents', 'SignInsByIP', 'SignInsByCredential', 'RecentSignIns', 'DelegatedSignIns', 'DirectoryActions', 'IPVerdicts')
    } else { @('NewRules', 'InboxRuleChanges', 'MailboxPermissionChanges', 'SentMessages', 'SafelistChanges', 'SharingChanges', 'SuspectUserSignIns', 'SuspectUserDevices', 'NewUsers', 'ChangedPasswords', 'MFADevices', 'IntuneDevices', 'AddedApps', 'MaliciousSPs', 'Delegations', 'MailboxAddIns', 'UserGrants', 'TransportRuleChanges', 'TransportRulesFlagged', 'ReceivedMailFindings', 'DefenderDetections', 'DirectoryAudits', 'RegisteredDevices', 'NonInteractiveSignIns', 'MailActivity') }
    foreach ($Section in $CsvSections) {
        $Rows = @($Results.$Section | Where-Object { $_ -and $_ -isnot [string] })
        if ($Rows.Count -eq 0) { continue }
        $Csv = @($Rows | ForEach-Object { & $Flatten $_ } | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
        $Files["findings/$Section.csv"] = $Utf8.GetBytes($Csv)
    }
    if ($Kind -eq 'NHI') {
        foreach ($Section in 'Mailboxes', 'Sites', 'InboxRules', 'ByIP') {
            $Rows = @($Results.WorkloadActivity.$Section | Where-Object { $_ })
            if ($Rows.Count -gt 0) { $Files["findings/Workload$Section.csv"] = $Utf8.GetBytes((@($Rows | ForEach-Object { & $Flatten $_ } | ConvertTo-Csv -NoTypeInformation) -join "`r`n")) }
        }
        $Credentials = @($Results.Exposure.CredentialDetails | Where-Object { $_ })
        if ($Credentials.Count -gt 0) { $Files['findings/Credentials.csv'] = $Utf8.GetBytes((@($Credentials | ForEach-Object { & $Flatten $_ } | ConvertTo-Csv -NoTypeInformation) -join "`r`n")) }
    } elseif ($Results.RiskState -and @($Results.RiskState.Detections).Count -gt 0) {
        $Files['findings/RiskDetections.csv'] = $Utf8.GetBytes((@($Results.RiskState.Detections | ForEach-Object { & $Flatten $_ } | ConvertTo-Csv -NoTypeInformation) -join "`r`n"))
    }
    if ($Results.Score) { $Files['score.json'] = $Utf8.GetBytes((ConvertTo-Json -InputObject $Results.Score -Depth 10)) }
    $Files['containment.json'] = $Utf8.GetBytes((ConvertTo-Json -InputObject @($Run.Containment | Where-Object { $_ }) -Depth 15))

    # Logbook: every line stamped with the case id, across the day partitions the case spans.
    $LogRows = @()
    try {
        $From = try { ([datetime]($Run.RequestedAt ?? $Run.ExtractedAt)).ToUniversalTime().AddDays(-1) } catch { $GeneratedUtc.AddDays(-30) }
        if ($From -lt $GeneratedUtc.AddDays(-60)) { $From = $GeneratedUtc.AddDays(-60) }
        $LogTable = Get-CIPPTable -TableName 'CippLogs'
        $Filter = "BecCaseId eq '$($CaseId -replace "'", "''")' and PartitionKey ge '$($From.ToString('yyyyMMdd'))' and PartitionKey le '$($GeneratedUtc.AddDays(1).ToString('yyyyMMdd'))'"
        $LogRows = @(Get-CIPPAzDataTableEntity @LogTable -Filter $Filter | Where-Object { $_ } | Sort-Object -Property Timestamp | ForEach-Object {
                $LogData = [string]$_.LogData
                # belt and braces: a copyField (password) never leaves the system through the package
                $LogData = [regex]::Replace($LogData, '"copyField"\s*:\s*"[^"]*"', '"copyField":"[redacted]"')
                [pscustomobject]@{
                    Timestamp = $_.Timestamp
                    Tenant    = $_.Tenant
                    API       = $_.API
                    Severity  = $_.Severity
                    Username  = $_.Username
                    Message   = $_.Message
                    LogData   = $LogData
                    RowKey    = $_.RowKey
                }
            })
    } catch {
        Write-Information "BEC evidence: logbook query failed for $CaseId`: $($_.Exception.Message)"
    }
    $Files['logbook.json'] = $Utf8.GetBytes((ConvertTo-Json -InputObject @($LogRows) -Depth 10))

    # Render the report PDFs server-side (the full report and the C-suite summary)
    # through the same builders and kit the report endpoints use. The BEC builder reads containment off
    # becData.Run, so attach the run block exactly as ExecGetBecReportPdf does. A render failure must not
    # lose the rest of the evidence, so it is caught and the package ships without the PDFs.
    if ($Kind -eq 'BEC') {
        try {
            $BecData = $Results
            $RunBlock = [pscustomobject]@{
                CaseId      = $Run.CaseId
                Status      = $Run.Status
                ExtractedAt = $Run.ExtractedAt
                RequestedAt = $Run.RequestedAt
                RequestedBy = $Run.RequestedBy
                Containment = $Run.Containment
            }
            $BecData | Add-Member -NotePropertyName 'Run' -NotePropertyValue $RunBlock -Force
            $ReportDefaults = try { (Get-CIPPBrandingSettings).reportDefaults } catch { $null }
            $FullId = [string]$ReportDefaults.bec
            $SummaryId = [string]$ReportDefaults.becSummary
            $TenantName = Get-CippReportTenantName -TenantFilter $TenantFilter -BrandingPresetId $FullId
            $DisplayName = @($Run.DisplayName, $Run.UserPrincipalName, $Run.UserId) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1
            $UserData = [pscustomobject]@{ displayName = $DisplayName; userPrincipalName = $Run.UserPrincipalName; id = $Run.UserId }
            $Full = Build-CippBecReportTree -UserData $UserData -BecData $BecData -TenantName $TenantName -DateFormat (Get-CippReportDateFormat -BrandingPresetId $FullId)
            $Files['report-full.pdf'] = ConvertTo-CippReportPdf -Blocks $Full.Blocks -Variables $Full.Variables -TenantName $TenantName -TenantFilter $TenantFilter -ReportName 'BEC Analysis Report' -BrandingPresetId $FullId
            $SummaryName = if ($SummaryId -eq $FullId) { $TenantName } else { Get-CippReportTenantName -TenantFilter $TenantFilter -BrandingPresetId $SummaryId }
            $Summary = Build-CippBecReportTree -UserData $UserData -BecData $BecData -TenantName $SummaryName -Variant summary -DateFormat (Get-CippReportDateFormat -BrandingPresetId $SummaryId)
            $Files['report-summary.pdf'] = ConvertTo-CippReportPdf -Blocks $Summary.Blocks -Variables $Summary.Variables -TenantName $SummaryName -TenantFilter $TenantFilter -ReportName 'BEC Analysis Report' -BrandingPresetId $SummaryId
        } catch {
            Write-Information "BEC evidence: server-side PDF render failed for $CaseId`: $($_.Exception.Message)"
        }
    } else {
        try {
            $ReportDefaults = try { (Get-CIPPBrandingSettings).reportDefaults } catch { $null }
            $FullId = [string]$ReportDefaults.nhi
            $SummaryId = [string]$ReportDefaults.nhiSummary
            $TenantName = Get-CippReportTenantName -TenantFilter $TenantFilter -BrandingPresetId $FullId
            $Full = Build-CippNhiReportTree -NhiData $Results -Containment @($Run.Containment) -TenantName $TenantName -DateFormat (Get-CippReportDateFormat -BrandingPresetId $FullId)
            $Files['report-full.pdf'] = ConvertTo-CippReportPdf -Blocks $Full.Blocks -Variables $Full.Variables -TenantName $TenantName -TenantFilter $TenantFilter -ReportName 'NHI Compromise Report' -BrandingPresetId $FullId
            $SummaryName = if ($SummaryId -eq $FullId) { $TenantName } else { Get-CippReportTenantName -TenantFilter $TenantFilter -BrandingPresetId $SummaryId }
            $Summary = Build-CippNhiReportTree -NhiData $Results -Containment @($Run.Containment) -TenantName $SummaryName -Variant summary -DateFormat (Get-CippReportDateFormat -BrandingPresetId $SummaryId)
            $Files['report-summary.pdf'] = ConvertTo-CippReportPdf -Blocks $Summary.Blocks -Variables $Summary.Variables -TenantName $SummaryName -TenantFilter $TenantFilter -ReportName 'NHI Executive Summary' -BrandingPresetId $SummaryId
        } catch {
            Write-Information "NHI evidence: server-side PDF render failed for $CaseId`: $($_.Exception.Message)"
        }
    }

    $Stream = [System.IO.MemoryStream]::new()
    $Archive = [System.IO.Compression.ZipArchive]::new($Stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        foreach ($Name in $Files.Keys) {
            $Entry = $Archive.CreateEntry($Name, [System.IO.Compression.CompressionLevel]::Optimal)
            $EntryStream = $Entry.Open()
            try { $EntryStream.Write($Files[$Name], 0, $Files[$Name].Length) } finally { $EntryStream.Dispose() }
        }
    } finally {
        $Archive.Dispose()
    }
    $ZipBytes = $Stream.ToArray()
    $Stream.Dispose()

    Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Exported the evidence package for $Kind case $CaseId ($($Files.Count) files, $([math]::Round($ZipBytes.Length / 1KB)) KB); the package was handed to the requester and not stored" -Sev 'Info'

    return [pscustomobject]@{
        CaseId    = $CaseId
        Bytes     = $ZipBytes.Length
        FileCount = $Files.Count
        ZipBytes  = $ZipBytes
    }
}
