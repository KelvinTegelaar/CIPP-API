function Push-DomainAnalyserDomain {
    <#
    .FUNCTIONALITY
        Entrypoint
    #>
    param($Item)
    $DomainTable = Get-CippTable -tablename 'Domains'
    $Filter = "PartitionKey eq 'TenantDomains' and RowKey eq '{0}'" -f $Item.RowKey
    $DomainObject = Get-CIPPAzDataTableEntity @DomainTable -Filter $Filter | Select-Object * -ExcludeProperty table

    try {
        $ConfigTable = Get-CippTable -tablename Config
        $Filter = "PartitionKey eq 'Domains' and RowKey eq 'Domains'"
        $Config = Get-CIPPAzDataTableEntity @ConfigTable -Filter $Filter

        $ValidResolvers = @('Google', 'CloudFlare')
        if ($ValidResolvers -contains $Config.Resolver) {
            $Resolver = $Config.Resolver
        } else {
            $Resolver = 'Google'
            $Config = @{
                PartitionKey = 'Domains'
                RowKey       = 'Domains'
                Resolver     = $Resolver
            }
            Add-CIPPAzDataTableEntity @ConfigTable -Entity $Config -Force
        }
    } catch {
        $Resolver = 'Google'
    }
    Set-DnsResolver -Resolver $Resolver
    Register-CIPPMailProviders

    $Domain = $DomainObject.RowKey
    # Microsoft hosts the DNS for onmicrosoft.com domains, so DNSSEC and MTA-STS cannot be configured and are not scored
    $IsMicrosoftDomain = $Domain -like '*.onmicrosoft.com'

    try {
        $Tenant = $DomainObject.TenantDetails | ConvertFrom-Json -ErrorAction Stop
    } catch {
        $Tenant = @{ Tenant = 'None' }
    }

    $Result = [PSCustomObject]@{
        Tenant                 = $Tenant.Tenant
        TenantID               = $Tenant.TenantGUID
        GUID                   = $($Domain.Replace('.', ''))
        LastRefresh            = $(Get-Date (Get-Date).ToUniversalTime() -UFormat '+%Y-%m-%dT%H:%M:%S.000Z')
        Domain                 = $Domain
        NSRecords              = (Read-NSRecord -Domain $Domain).Records
        ExpectedSPFRecord      = ''
        ActualSPFRecord        = ''
        SPFPassAll             = ''
        ActualMXRecords        = ''
        MXPassTest             = ''
        DMARCPresent           = ''
        DMARCFullPolicy        = ''
        DMARCActionPolicy      = ''
        DMARCSubdomainPolicy   = ''
        DMARCReportingActive   = ''
        DMARCPercentagePass    = ''
        DNSSECPresent          = ''
        MailProvider           = ''
        DKIMEnabled            = ''
        DKIMRecords            = ''
        MSCNAMEDKIMSelectors   = ''
        EnterpriseEnrollment   = ''
        EnterpriseRegistration = ''
        AutoDiscover           = ''
        MTASTS                 = ''
        Score                  = ''
        MaximumScore           = $IsMicrosoftDomain ? 140 : 160
        ScorePercentage        = ''
        ScoreExplanation       = ''
    }

    $Scores = [PSCustomObject]@{
        SPFPresent           = 10
        SPFCorrectAll        = 20
        MXRecommended        = 10
        DMARCPresent         = 10
        DMARCSetQuarantine   = 20
        DMARCSetReject       = 30
        DMARCReportingActive = 20
        DMARCPercentageGood  = 20
        DNSSECPresent        = 10
        DKIMActiveAndWorking = 20
        MTASTSEnforced       = 10
        MTASTSTesting        = 5
    }

    $ScoreDomain = 0
    # Setup Score Explanation
    $ScoreExplanation = [System.Collections.Generic.List[object]]::new()
    # Points is what the finding costs the score; 0 for checks that are reported but not scored.
    $Explain = { param($Check, $Finding, $Points = 0) $ScoreExplanation.Add([PSCustomObject]@{ Check = $Check; Finding = $Finding; Points = $Points }) }

    #Region MX Check
    $MXRecord = Read-MXRecord -Domain $Domain -ErrorAction Stop
    # A failed lookup is not an empty MX set: saving it would read as every record removed and flip the MX change alert
    if ($MXRecord.LookupFailed -and -not [string]::IsNullOrEmpty($DomainObject.DomainAnalyser)) {
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message "Kept the previous Domain Analyser result for $Domain because its MX lookup failed: $($MXRecord.ValidationFails -join ' ')" -sev Warning
        return
    }

    $Result.ExpectedSPFRecord = $MXRecord.ExpectedInclude
    $Result.MXPassTest = $false
    $Result.ActualMXRecords = $MXRecord.Records

    # Check fail counts to ensure all tests pass
    #$MXWarnCount = $MXRecord.ValidationWarns | Measure-Object | Select-Object -ExpandProperty Count
    $MXFailCount = $MXRecord.ValidationFails | Measure-Object | Select-Object -ExpandProperty Count

    if ($MXFailCount -eq 0) {
        $Result.MXPassTest = $true
        $ScoreDomain += $Scores.MXRecommended
    } else {
        & $Explain 'MX' 'MX record did not pass validation' $Scores.MXRecommended
    }

    if ([string]::IsNullOrEmpty($MXRecord.MailProvider)) {
        $Result.MailProvider = 'Unknown'
    } else {
        $Result.MailProvider = $MXRecord.MailProvider.Name
    }
    #EndRegion MX Check

    #Region SPF Check
    $SPFRecord = $null
    try {
        $SPFRecord = Read-SpfRecord -Domain $Domain -ErrorAction Stop
        if ($SPFRecord.RecordCount -gt 0) {
            $Result.ActualSPFRecord = $SPFRecord.Record
            if ($SPFRecord.RecordCount -eq 1) {
                $ScoreDomain += $Scores.SPFPresent
            } else {
                & $Explain 'SPF' 'Multiple SPF records detected' $Scores.SPFPresent
            }
        } else {
            $Result.ActualSPFRecord = 'No SPF Record'
            & $Explain 'SPF' 'No SPF Record Found' $Scores.SPFPresent
        }
    } catch {
        $Message = 'SPF Error'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message $Message -LogData (Get-CippException -Exception $_) -sev Error
    }


    # Check warning + fail counts to ensure all tests pass
    #$SPFWarnCount = $SPFRecord.ValidationWarns | Measure-Object | Select-Object -ExpandProperty Count
    $SPFFailCount = $SPFRecord.ValidationFails | Measure-Object | Select-Object -ExpandProperty Count
    $Result.SPFPassAll = $false

    if ($SPFRecord -and $SPFFailCount -eq 0) {
        $ScoreDomain += $Scores.SPFCorrectAll
        $Result.SPFPassAll = $true
    } else {
        & $Explain 'SPF' 'SPF record did not pass validation' $Scores.SPFCorrectAll
    }
    #EndRegion SPF Check

    #Region DMARC Check
    try {
        $DMARCPolicy = Read-DmarcPolicy -Domain $Domain -ErrorAction Stop
        $Policy = $DMARCPolicy.Policy
        $SubdomainPolicy = $DMARCPolicy.SubdomainPolicy

        if ([string]::IsNullOrEmpty($DMARCPolicy.Record)) {
            $Result.DMARCPresent = $false
            & $Explain 'DMARC' 'No DMARC Records Found' ($Scores.DMARCPresent + $Scores.DMARCSetReject + $Scores.DMARCReportingActive + $Scores.DMARCPercentageGood)
        } else {
            $Result.DMARCPresent = $true
            $ScoreDomain += $Scores.DMARCPresent

            $Result.DMARCFullPolicy = $DMARCPolicy.Record
            $Result.DMARCSubdomainPolicy = [cultureinfo]::InvariantCulture.TextInfo.ToTitleCase("$SubdomainPolicy")
            if ($Policy -eq 'reject' -and $SubdomainPolicy -eq 'reject') {
                $Result.DMARCActionPolicy = 'Reject'
                $ScoreDomain += $Scores.DMARCSetReject
            }
            # sp covers every subdomain, including unused ones nobody remembers.
            if ($Policy -ne 'none' -and $SubdomainPolicy -eq 'none') {
                & $Explain 'DMARC' 'DMARC subdomain policy is none, so any subdomain can be spoofed. Set sp=reject' $(if ($Policy -eq 'reject') { $Scores.DMARCSetReject } else { 0 })
            } elseif ($Policy -eq 'reject' -and $SubdomainPolicy -eq 'quarantine') {
                & $Explain 'DMARC' 'DMARC subdomain policy is only quarantine. Set sp=reject' $Scores.DMARCSetReject
            }
            if ($Policy -eq 'none') {
                $Result.DMARCActionPolicy = 'None'
                & $Explain 'DMARC' 'DMARC is not being enforced' $Scores.DMARCSetReject
            }
            if ($Policy -eq 'quarantine') {
                $Result.DMARCActionPolicy = 'Quarantine'
                $ScoreDomain += $Scores.DMARCSetQuarantine
                & $Explain 'DMARC' 'DMARC Partially Enforced with quarantine' ($Scores.DMARCSetReject - $Scores.DMARCSetQuarantine)
            }

            $ReportEmailCount = $DMARCPolicy.ReportingEmails | Measure-Object | Select-Object -ExpandProperty Count
            if ($ReportEmailCount -gt 0) {
                $Result.DMARCReportingActive = $true
                $ScoreDomain += $Scores.DMARCReportingActive
            } else {
                $Result.DMARCReportingActive = $False
                & $Explain 'DMARC' 'DMARC Reporting not Configured' $Scores.DMARCReportingActive
            }

            if ($DMARCPolicy.Percent -eq 100) {
                $Result.DMARCPercentagePass = $true
                $ScoreDomain += $Scores.DMARCPercentageGood
            } else {
                $Result.DMARCPercentagePass = $false
                & $Explain 'DMARC' 'DMARC Not Checking All Messages' $Scores.DMARCPercentageGood
            }
        }
    } catch {
        $Message = 'DMARC Error'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message $Message -LogData (Get-CippException -Exception $_) -sev Error
        #return $Message
    }
    #EndRegion DMARC Check

    #Region DNS Sec Check
    try {
        $DNSSECResult = Test-DNSSEC -Domain $Domain -ErrorAction Stop
        $DNSSECFailCount = $DNSSECResult.ValidationFails | Measure-Object | Select-Object -ExpandProperty Count
        $DNSSECWarnCount = $DNSSECResult.ValidationFails | Measure-Object | Select-Object -ExpandProperty Count
        if (($DNSSECFailCount + $DNSSECWarnCount) -eq 0) {
            $Result.DNSSECPresent = $true
            if (-not $IsMicrosoftDomain) { $ScoreDomain = $ScoreDomain + $Scores.DNSSECPresent }
        } else {
            $Result.DNSSECPresent = $false
            if (-not $IsMicrosoftDomain) { & $Explain 'DNSSEC' 'DNSSEC Not Configured or Enabled' $Scores.DNSSECPresent }
        }
    } catch {
        $Message = 'DNSSEC Error'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message $Message -LogData (Get-CippException -Exception $_) -sev Error
        #return $Message
    }
    #EndRegion DNS Sec Check

    #Region DKIM Check
    try {
        $DkimParams = @{
            Domain                       = $Domain
            FallbackToMicrosoftSelectors = $true
        }
        if (![string]::IsNullOrEmpty($DomainObject.DkimSelectors)) {
            $DkimParams.Selectors = $DomainObject.DkimSelectors | ConvertFrom-Json
        }
        # Check if its a onmicrosoft.com domain and add special selectors for these
        if ($Domain -match 'onmicrosoft.com' -and $Domain -notmatch 'mail.onmicrosoft.com') {
            $DKIMSelector1Value = "selector1-$($Domain -replace '\.', '-' )"
            $DKIMSelector2Value = "selector2-$($Domain -replace '\.', '-' )"
            $DkimParams.Selectors = @("$DKIMSelector1Value", "$DKIMSelector2Value")
        }

        $DkimRecord = Read-DkimRecord @DkimParams -ErrorAction Stop

        $DkimRecordCount = $DkimRecord.Records | Measure-Object | Select-Object -ExpandProperty Count
        $DkimFailCount = $DkimRecord.ValidationFails | Measure-Object | Select-Object -ExpandProperty Count
        #$DkimWarnCount = $DkimRecord.ValidationWarns | Measure-Object | Select-Object -ExpandProperty Count
        if ($DkimRecordCount -gt 0 -and $DkimFailCount -eq 0) {
            $Result.DKIMEnabled = $true
            $ScoreDomain += $Scores.DKIMActiveAndWorking
            $Result.DKIMRecords = $DkimRecord.Records | Select-Object Selector, Record
        } else {
            $Result.DKIMEnabled = $false
            & $Explain 'DKIM' 'DKIM Not Configured' $Scores.DKIMActiveAndWorking
        }

        # Persist the selectors the analyser just discovered so GetDkimSelectors reads them from the
        # Domains table instead of returning nothing (mirrors how Invoke-ListDomainHealth/ExecDnsConfig store them).
        $DiscoveredSelectors = @($DkimRecord.Selectors | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) | Sort-Object -Unique
        if ($DiscoveredSelectors.Count -gt 0) {
            $DkimSelectorsJson = [string]($DiscoveredSelectors | ConvertTo-Json -Compress)
            if ($DomainObject.PSObject.Properties.Name -notcontains 'DkimSelectors') {
                $DomainObject | Add-Member -MemberType NoteProperty -Name DkimSelectors -Value $DkimSelectorsJson -Force
            } else {
                $DomainObject.DkimSelectors = $DkimSelectorsJson
            }
        }
    } catch {
        $Message = 'DKIM Exception'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message $Message -LogData (Get-CippException -Exception $_) -sev Error
        #return $Message
    }
    #EndRegion DKIM Check

    #Region Intune Enrollment CNAME Check
    try {
        # Check enterpriseenrollment CNAME
        $EnrollmentResult = Resolve-DnsHttpsQuery -Domain "enterpriseenrollment.$Domain" -RecordType CNAME
        if ($EnrollmentResult.Answer) {
            $EnrollmentCNAME = ($EnrollmentResult.Answer | Where-Object { $_.type -eq 5 }).data -replace '\.$'
            if ($EnrollmentCNAME -eq 'enterpriseenrollment-s.manage.microsoft.com') {
                $Result.EnterpriseEnrollment = 'Correct'
            } elseif ($EnrollmentCNAME -eq 'enterpriseenrollment.manage.microsoft.com') {
                $Result.EnterpriseEnrollment = 'Legacy'
                & $Explain 'Intune Enrollment' 'Enterprise Enrollment CNAME points to legacy endpoint (enterpriseenrollment.manage.microsoft.com)'
            } else {
                $Result.EnterpriseEnrollment = "Unexpected: $EnrollmentCNAME"
                & $Explain 'Intune Enrollment' 'Enterprise Enrollment CNAME points to unexpected target'
            }
        } else {
            $Result.EnterpriseEnrollment = 'No CNAME'
            & $Explain 'Intune Enrollment' 'No Enterprise Enrollment CNAME record found'
        }
    } catch {
        $Result.EnterpriseEnrollment = 'Error'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message "Enterprise Enrollment CNAME error for $Domain" -LogData (Get-CippException -Exception $_) -sev Error
    }

    try {
        # Check enterpriseregistration CNAME
        $RegistrationResult = Resolve-DnsHttpsQuery -Domain "enterpriseregistration.$Domain" -RecordType CNAME
        if ($RegistrationResult.Answer) {
            $RegistrationCNAME = ($RegistrationResult.Answer | Where-Object { $_.type -eq 5 }).data -replace '\.$'
            if ($RegistrationCNAME -eq 'enterpriseregistration.windows.net') {
                $Result.EnterpriseRegistration = 'Correct'
            } else {
                $Result.EnterpriseRegistration = "Unexpected: $RegistrationCNAME"
                & $Explain 'Intune Enrollment' 'Enterprise Registration CNAME points to unexpected target'
            }
        } else {
            $Result.EnterpriseRegistration = 'No CNAME'
            & $Explain 'Intune Enrollment' 'No Enterprise Registration CNAME record found'
        }
    } catch {
        $Result.EnterpriseRegistration = 'Error'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message "Enterprise Registration CNAME error for $Domain" -LogData (Get-CippException -Exception $_) -sev Error
    }
    #EndRegion Intune Enrollment CNAME Check

    #Region AutoDiscover Check
    try {
        $AutoDiscoverRecord = Read-AutoDiscoverRecord -Domain $Domain
        $AutoDiscoverFailCount = $AutoDiscoverRecord.ValidationFails | Measure-Object | Select-Object -ExpandProperty Count
        $AutoDiscoverWarnCount = $AutoDiscoverRecord.ValidationWarns | Measure-Object | Select-Object -ExpandProperty Count
        if ($AutoDiscoverFailCount -eq 0 -and $AutoDiscoverWarnCount -eq 0) {
            $Result.AutoDiscover = 'Correct'
        } elseif ($AutoDiscoverFailCount -eq 0) {
            $Result.AutoDiscover = "$($AutoDiscoverRecord.RecordType): $($AutoDiscoverRecord.Record)"
            & $Explain 'AutoDiscover' "AutoDiscover $($AutoDiscoverRecord.RecordType) record points to unexpected target"
        } else {
            $Result.AutoDiscover = 'No Record'
            & $Explain 'AutoDiscover' 'No AutoDiscover DNS record found'
        }
    } catch {
        $Result.AutoDiscover = 'Error'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message "AutoDiscover check error for $Domain" -LogData (Get-CippException -Exception $_) -sev Error
    }
    #EndRegion AutoDiscover Check

    #Region MTA-STS Check
    $MtaStsResult = $null
    try {
        if ($IsMicrosoftDomain) {
            $Result.MTASTS = 'Not applicable'
        } else {
            $MtaStsResult = Test-MtaSts -Domain $Domain
            $Result.MTASTS = if (-not $MtaStsResult.StsRecord.Record -and -not $MtaStsResult.StsPolicy.Mode) {
                'Not configured'
            } elseif ($MtaStsResult.StsRecord.IsValid -and $MtaStsResult.StsPolicy.IsValid) {
                $MtaStsResult.StsPolicy.Mode -eq 'enforce' ? 'Enforced' : 'Testing'
            } else {
                'Invalid'
            }
            switch ($Result.MTASTS) {
                'Enforced' { $ScoreDomain = $ScoreDomain + $Scores.MTASTSEnforced }
                'Testing' {
                    $ScoreDomain = $ScoreDomain + $Scores.MTASTSTesting
                    & $Explain 'MTA-STS' 'MTA-STS policy is in testing mode' ($Scores.MTASTSEnforced - $Scores.MTASTSTesting)
                }
                default { & $Explain 'MTA-STS' "MTA-STS $($Result.MTASTS.ToLower())" $Scores.MTASTSEnforced }
            }
        }
    } catch {
        $Result.MTASTS = 'Error'
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message "MTA-STS check error for $Domain" -LogData (Get-CippException -Exception $_) -sev Error
    }
    #EndRegion MTA-STS Check

    #Region MSCNAME DKIM Records
    # Get Microsoft DKIM CNAME selector Records
    # Ugly, but i needed to create a scope/loop i could break out of without breaking the rest of the function
    foreach ($d in $Domain) {
        try {
            # Test if DKIM is enabled, skip domain if it is
            if ($Result.DKIMEnabled -eq $true) {
                continue
            }
            # Test if its a onmicrosoft.com domain, skip domain if it is
            if ($Domain -match 'onmicrosoft.com') {
                continue
            }
            # Test if there are already MSCNAME values set, skip domain if there is
            if ($null -ne $DomainObject.DomainAnalyser) {
                $CurrentMSCNAMEInfo = ConvertFrom-Json $DomainObject.DomainAnalyser -Depth 10
                if (![string]::IsNullOrWhiteSpace($CurrentMSCNAMEInfo.MSCNAMEDKIMSelectors.selector1.Value) -and
                    ![string]::IsNullOrWhiteSpace($CurrentMSCNAMEInfo.MSCNAMEDKIMSelectors.selector2.Value)) {
                    $Result.MSCNAMEDKIMSelectors = $CurrentMSCNAMEInfo.MSCNAMEDKIMSelectors
                    continue
                }
            }

            # Get the DKIM record from EXO. This is the only way to get the correct values for the MSCNAME records since the new format was introduced in May 2025.
            $DKIM = (New-ExoRequest -tenantid $Tenant.Tenant -cmdlet 'Get-DkimSigningConfig' -Select 'Domain,Selector1CNAME,Selector2CNAME') | Where-Object { $_.Domain -eq $Domain }

            # If no DKIM signing record is found, create a new disabled one
            if ($null -eq $DKIM) {
                Write-Information 'No DKIM record found in EXO - Creating new signing'
                $NewDKIMSigningRequest = New-ExoRequest -tenantid $Tenant.Tenant -cmdlet 'New-DkimSigningConfig' -cmdParams @{  KeySize = 2048; DomainName = $Domain; Enabled = $false }
                $Selector1Value = $NewDKIMSigningRequest.Selector1CNAME
                $Selector2Value = $NewDKIMSigningRequest.Selector2CNAME
            } else {
                $Selector1Value = $DKIM.Selector1CNAME
                $Selector2Value = $DKIM.Selector2CNAME
            }


            # Create the MSCNAME object
            $MSCNAMERecords = [PSCustomObject]@{
                Domain    = $Domain
                selector1 = @{
                    Hostname = 'selector1._domainkey'
                    Value    = $Selector1Value
                }
                selector2 = @{
                    Hostname = 'selector2._domainkey'
                    Value    = $Selector2Value
                }
            }
            $Result.MSCNAMEDKIMSelectors = $MSCNAMERecords
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message "MS CNAME DKIM error: $($ErrorMessage.NormalizedError)" -LogData $ErrorMessage -sev Error
        }
    }
    #EndRegion MSCNAME DKIM Records
    # Final Score
    $Result.Score = $ScoreDomain
    $Result.ScorePercentage = [int](($Result.Score / $Result.MaximumScore) * 100)
    $Result.ScoreExplanation = @($ScoreExplanation)

    $Json = (ConvertTo-Json -InputObject $Result -Depth 5 -Compress).ToString()

    if ($DomainObject.PSObject.Properties.Name -notcontains 'DomainAnalyser') {
        $DomainObject | Add-Member -MemberType NoteProperty -Name DomainAnalyser -Value $Json
    } else {
        $DomainObject.DomainAnalyser = $Json
    }

    # Per-check DNSHealth messages, kept beside the result so the domain report can explain findings without re-querying DNS
    $Checks = [ordered]@{ MX = $MXRecord; SPF = $SPFRecord; DMARC = $DMARCPolicy; DNSSEC = $DNSSECResult; DKIM = $DkimRecord; MTASTS = $MtaStsResult }
    $CheckResults = [ordered]@{}
    foreach ($Name in @($Checks.Keys)) {
        if ($Checks[$Name]) {
            $CheckResults[$Name] = @{ Passes = @($Checks[$Name].ValidationPasses); Warns = @($Checks[$Name].ValidationWarns); Fails = @($Checks[$Name].ValidationFails) }
        }
    }
    $DomainObject | Add-Member -NotePropertyName DomainAnalyserChecks -NotePropertyValue ([string](ConvertTo-Json -InputObject $CheckResults -Depth 4 -Compress)) -Force

    try {
        $DomainTable.Entity = $DomainObject
        $DomainTable.Force = $true
        Add-CIPPAzDataTableEntity @DomainTable -Entity $DomainObject -Force
    } catch {
        Write-LogMessage -API 'DomainAnalyser' -tenant $DomainObject.TenantId -message "Error saving domain $Domain to table " -sev Error -LogData (Get-CippException -Exception $_)
    }
    return $Result
}
