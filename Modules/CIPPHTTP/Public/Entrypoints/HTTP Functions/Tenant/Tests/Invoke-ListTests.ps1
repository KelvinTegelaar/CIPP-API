function Invoke-ListTests {
    <#
    .SYNOPSIS
        Lists tests for a tenant, optionally filtered by report ID

    .FUNCTIONALITY
        Entrypoint

    .ROLE
        Tenant.Reports.Read
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $TriggerMetadata.FunctionName

    $TenantFilter = $Request.Query.tenantFilter ?? $Request.Body.tenantFilter
    $ReportId = $Request.Query.reportId ?? $Request.Body.reportId
    # When true, return only the aggregated TestCounts (per-type pass/fail/etc totals) and skip
    # the per-result markdown/metadata enrichment and the SecureScore/MFAState/License DB reads.
    $SummaryOnly = ($Request.Query.summaryOnly -eq $true) -or ($Request.Body.summaryOnly -eq $true)

    if (-not $TenantFilter) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Error = 'TenantFilter parameter is required' }
            })
    }

    try {
        $TestResultsData = Get-CIPPTestResults -TenantFilter $TenantFilter

        $IdentityTotal = 0
        $DevicesTotal = 0
        $CustomTotal = 0
        $IdentityTests = @()
        $DevicesTests = @()
        $CustomTests = @()

        $NormalizeTestIds = {
            param($Value)

            if ($null -eq $Value) {
                return @()
            }

            if ($Value -is [string]) {
                return @($Value)
            }

            if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
                return @($Value | ForEach-Object {
                        if ($_ -is [pscustomobject] -and $_.PSObject.Properties['id']) {
                            [string]$_.id
                        } else {
                            [string]$_
                        }
                    })
            }

            return @([string]$Value)
        }

        $TestsRootPath = Join-Path $env:CIPPRootPath 'Modules\CIPPTests\Public\Tests'

        if ($ReportId) {
            $ReportJsonFiles = [System.IO.Directory]::EnumerateFiles($TestsRootPath, 'report.json', [System.IO.SearchOption]::AllDirectories)
            $ReportFound = $false

            $MatchingReport = $ReportJsonFiles | Where-Object {
                [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($_)).ToLower() -eq $ReportId.ToLower()
            } | Select-Object -First 1

            if ($MatchingReport) {
                try {
                    $ReportContent = [System.IO.File]::ReadAllText($MatchingReport) | ConvertFrom-Json
                    if ($ReportContent.IdentityTests) {
                        $IdentityTests = & $NormalizeTestIds $ReportContent.IdentityTests
                        $IdentityTotal = @($IdentityTests).Count
                    }
                    if ($ReportContent.DevicesTests) {
                        $DevicesTests = & $NormalizeTestIds $ReportContent.DevicesTests
                        $DevicesTotal = @($DevicesTests).Count
                    }
                    if ($ReportContent.CustomTests) {
                        $CustomTests = & $NormalizeTestIds $ReportContent.CustomTests
                        $CustomTotal = @($CustomTests).Count
                    }
                    $ReportFound = $true
                } catch {
                    Write-LogMessage -API $APIName -tenant $TenantFilter -message "Error reading report.json: $($_.Exception.Message)" -sev Warning
                }
            }

            # Fall back to database if not found in JSON files
            if (-not $ReportFound) {
                $ReportTable = Get-CippTable -tablename 'CippReportTemplates'
                $Filter = "PartitionKey eq 'Report' and RowKey eq '{0}'" -f (ConvertTo-CIPPODataFilterValue -Value $ReportId)
                $ReportTemplate = Get-CIPPAzDataTableEntity @ReportTable -Filter $Filter

                if ($ReportTemplate) {
                    if ($ReportTemplate.identityTests) {
                        $IdentityTests = & $NormalizeTestIds ($ReportTemplate.identityTests | ConvertFrom-Json)
                        $IdentityTotal = @($IdentityTests).Count
                    }

                    if ($ReportTemplate.DevicesTests) {
                        $DevicesTests = & $NormalizeTestIds ($ReportTemplate.DevicesTests | ConvertFrom-Json)
                        $DevicesTotal = @($DevicesTests).Count
                    }

                    if ($ReportTemplate.CustomTests) {
                        $CustomTests = & $NormalizeTestIds ($ReportTemplate.CustomTests | ConvertFrom-Json)
                        $CustomTotal = @($CustomTests).Count
                    }
                    $ReportFound = $true
                } else {
                    Write-LogMessage -API $APIName -tenant $TenantFilter -message "Report template '$ReportId' not found" -sev Warning
                }
            }

            # Filter tests if report was found
            if ($ReportFound) {
                $AllReportTests = @($IdentityTests) + @($DevicesTests) + @($CustomTests)
                # Use HashSet for O(1) lookup performance
                $TestLookup = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($test in $AllReportTests) {
                    if (-not [string]::IsNullOrWhiteSpace($test)) {
                        [void]$TestLookup.Add([string]$test)
                    }
                }
                $FilteredTests = $TestResultsData.TestResults | Where-Object { $TestLookup.Contains($_.RowKey) }
                $TestResultsData.TestResults = @($FilteredTests)
            } else {
                $TestResultsData.TestResults = @()
            }
        } else {
            $IdentityTotal = @($TestResultsData.TestResults | Where-Object { $_.TestType -eq 'Identity' }).Count
            $DevicesTotal = @($TestResultsData.TestResults | Where-Object { $_.TestType -eq 'Devices' }).Count
            $CustomTotal = @($TestResultsData.TestResults | Where-Object { $_.TestType -eq 'Custom' }).Count
        }

        $IdentityResults = $TestResultsData.TestResults | Where-Object { $_.TestType -eq 'Identity' }
        $DeviceResults = $TestResultsData.TestResults | Where-Object { $_.TestType -eq 'Devices' }
        $CustomResultsForCounts = $TestResultsData.TestResults | Where-Object { $_.TestType -eq 'Custom' }

        if (-not $SummaryOnly) {
            # Build lookup of custom script metadata (latest version per ScriptGuid)
            $CustomScriptMetadataLookup = @{}
            $CustomResults = @($TestResultsData.TestResults | Where-Object { $_.TestType -eq 'Custom' })
            if ($CustomResults.Count -gt 0) {
                $CustomScriptsTable = Get-CippTable -tablename 'CustomPowershellScripts'
                $CustomScripts = @(Get-CIPPAzDataTableEntity @CustomScriptsTable -Filter "PartitionKey eq 'CustomScript'")

                if ($CustomScripts.Count -gt 0) {
                    $LatestCustomScripts = $CustomScripts |
                        Group-Object -Property ScriptGuid |
                        ForEach-Object {
                            $_.Group | Sort-Object -Property Version -Descending | Select-Object -First 1
                        }

                    foreach ($Script in @($LatestCustomScripts)) {
                        if (-not [string]::IsNullOrWhiteSpace($Script.ScriptGuid)) {
                            $CustomScriptMetadataLookup[$Script.ScriptGuid] = [PSCustomObject]@{
                                Description      = $Script.Description ?? ''
                                ReturnType       = $Script.ReturnType ?? 'JSON'
                                MarkdownTemplate = $Script.MarkdownTemplate ?? ''
                            }
                        }
                    }
                }
            }

            # Descriptions from the markdown beside each test. They only change with a release, so each worker reads them once.
            if (-not $script:CippTestDescriptions) {
                $Descriptions = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $SeenKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($MdPath in [System.IO.Directory]::EnumerateFiles($TestsRootPath, '*.md', [System.IO.SearchOption]::AllDirectories)) {
                    $MdKey = [System.IO.Path]::GetFileNameWithoutExtension($MdPath)
                    if (-not $SeenKeys.Add($MdKey)) { continue }
                    try {
                        $MdContent = [System.IO.File]::ReadAllText($MdPath)
                        if ($MdContent) {
                            $Description = ($MdContent -split '<!--- Results --->')[0].Trim()
                            $Descriptions[$MdKey] = ($Description -split '%TestResult%')[0].Trim()
                        }
                    } catch {
                        #Test
                    }
                }
                $script:CippTestDescriptions = $Descriptions
            }

            foreach ($TestResult in $TestResultsData.TestResults) {
                $Description = $null
                if ($script:CippTestDescriptions.TryGetValue(('Invoke-CippTest{0}' -f $TestResult.RowKey), [ref]$Description)) {
                    $TestResult.PSObject.Properties.Remove('Description')
                    $TestResult.PSObject.Properties.Add([psnoteproperty]::new('Description', $Description))
                }

                if ($TestResult.TestType -eq 'Custom') {
                    $ScriptGuid = ($TestResult.RowKey -replace '^CustomScript-', '')
                    if (-not [string]::IsNullOrWhiteSpace($ScriptGuid) -and $CustomScriptMetadataLookup.ContainsKey($ScriptGuid)) {
                        $CustomMetadata = $CustomScriptMetadataLookup[$ScriptGuid]
                        foreach ($Name in 'Description', 'ReturnType', 'MarkdownTemplate') {
                            $TestResult.PSObject.Properties.Remove($Name)
                            $TestResult.PSObject.Properties.Add([psnoteproperty]::new($Name, $CustomMetadata.$Name))
                        }
                    }
                }
            }
        }

        $TestCounts = @{
            Identity = @{
                Passed         = @($IdentityResults | Where-Object { $_.Status -eq 'Passed' }).Count
                Failed         = @($IdentityResults | Where-Object { $_.Status -in @('Failed', 'Active', 'Postponed') }).Count
                NeedsAttention = @($IdentityResults | Where-Object { $_.Status -eq 'Investigate' }).Count
                Skipped        = @($IdentityResults | Where-Object { $_.Status -eq 'Skipped' }).Count
                Informational  = @($IdentityResults | Where-Object { $_.Status -in @('Informational', 'Unlicensed') }).Count
                Total          = $IdentityTotal
            }
            Devices  = @{
                Passed         = @($DeviceResults | Where-Object { $_.Status -eq 'Passed' }).Count
                Failed         = @($DeviceResults | Where-Object { $_.Status -in @('Failed', 'Active', 'Postponed') }).Count
                NeedsAttention = @($DeviceResults | Where-Object { $_.Status -eq 'Investigate' }).Count
                Skipped        = @($DeviceResults | Where-Object { $_.Status -eq 'Skipped' }).Count
                Informational  = @($DeviceResults | Where-Object { $_.Status -in @('Informational', 'Unlicensed') }).Count
                Total          = $DevicesTotal
            }
            Custom   = @{
                Passed         = @($CustomResultsForCounts | Where-Object { $_.Status -eq 'Passed' }).Count
                Failed         = @($CustomResultsForCounts | Where-Object { $_.Status -eq 'Failed' }).Count
                NeedsAttention = @($CustomResultsForCounts | Where-Object { $_.Status -eq 'Investigate' }).Count
                Skipped        = @($CustomResultsForCounts | Where-Object { $_.Status -eq 'Skipped' }).Count
                Informational  = @($CustomResultsForCounts | Where-Object { $_.Status -in @('Informational', 'Unlicensed') }).Count
                Total          = $CustomTotal
            }
        }

        if ($SummaryOnly) {
            # Return only the aggregated counts; skip the SecureScore/MFAState/License DB reads
            # and the full per-result payload.
            $StatusCode = [HttpStatusCode]::OK
            $Body = [PSCustomObject]@{
                TenantFilter = $TenantFilter
                TestCounts   = $TestCounts
            }
        } else {
            $TestResultsData | Add-Member -NotePropertyName 'TestCounts' -NotePropertyValue $TestCounts -Force

            # Only what the dashboard's secure score and MFA cards read; full rows are on ListDBCache and ListMFAUsers
            $SecureScoreData = New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'SecureScore' -Fields 'createdDateTime', 'currentScore', 'maxScore'
            if ($SecureScoreData) {
                $TestResultsData | Add-Member -NotePropertyName 'SecureScore' -NotePropertyValue @($SecureScoreData) -Force
            }
            $MFAStateData = New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'MFAState' -Fields 'AccountEnabled', 'PerUser', 'MFARegistration', 'MFAMethods', 'CoveredByCA', 'CoveredBySD'
            if ($MFAStateData) {
                $TestResultsData | Add-Member -NotePropertyName 'MFAState' -NotePropertyValue @($MFAStateData) -Force
            }

            $LicenseData = New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'LicenseOverview'
            if ($LicenseData) {
                $TestResultsData | Add-Member -NotePropertyName 'LicenseData' -NotePropertyValue @($LicenseData) -Force
            }

            $StatusCode = [HttpStatusCode]::OK
            $Body = $TestResultsData
        }

    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API $APIName -tenant $TenantFilter -message "Error retrieving tests: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = [HttpStatusCode]::InternalServerError
        $Body = @{ Error = $ErrorMessage.NormalizedError }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
