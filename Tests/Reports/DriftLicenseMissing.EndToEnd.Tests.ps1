# Runs the real alignment -> drift -> drift email chain over the compare rows unlicensed standards
# write, with only table reads and the send mocked. A standard the tenant is not licensed for must
# neither count as a pending or denied deviation nor reach the drift email, including one that was
# already marked Denied before it started reporting the missing licence.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Remove-CIPPAzDataTableEntity { param($TableName, $Entity) }
    function Get-TenantGroups { param() }
    function Get-CIPPTenantLookup { param() }
    function Test-CIPPStandardLicense { param($StandardName, $TenantFilter, $Preset) }
    function New-GraphBulkRequest { param($Requests, $tenantid, $asapp) }
    function New-CIPPAlertTemplate { param($Format, $Data, $CIPPURL, $Tenant, $InputObject, $AuditLogLink) }
    function Send-CIPPAlert { param($Type, $Title, $HTMLContent, $JSONContent, $TenantFilter, $altEmail, $altWebhook) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Functions/Get-CIPPTenantAlignment.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPDrift.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantPartitionKey.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantDriftState.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPActivityTriggers/Public/Entrypoints/Activity Triggers/Standards/Push-CIPPDriftManagement.ps1')

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:Report = @{ action = @(@{ value = 'Report' }) }
    $script:DriftTemplate = [pscustomobject]@{
        RowKey = 'drift-1'
        GUID   = 'drift-1'
        JSON   = @{
            templateName = 'Drift'
            type         = 'drift'
            tenantFilter = @(@{ value = 'AllTenants'; type = 'Tenant' })
            standards    = @{
                ConditionalAccessTemplate  = @(@{ TemplateList = @{ value = 'ca-1'; label = 'Require MFA for admins' }; action = @(@{ value = 'Report' }) })
                DefenderCompliancePolicy   = $script:Report
                DeployCheckChromeExtension = $script:Report
                AuditLog                   = $script:Report
            }
        } | ConvertTo-Json -Depth 10
    }

    function script:New-ReportRow {
        param([string]$RowKey, $Value, [bool]$LicenseAvailable)
        [pscustomobject]@{
            PartitionKey     = $script:Tenant
            RowKey           = $RowKey
            Value            = $Value
            TimeStamp        = [datetimeoffset]::UtcNow
            LicenseAvailable = $LicenseAvailable
            CurrentValue     = ''
            ExpectedValue    = ''
        }
    }

    # What the standards write on a tenant without Entra P1 or Intune.
    function script:New-UnlicensedRows {
        $IntuneMissing = 'License Missing: This tenant is not licensed for the following capabilities: INTUNE_A,MDM_Services,EMS,SCCM,MICROSOFTINTUNEPLAN1'
        @(
            script:New-ReportRow -RowKey 'standards.ConditionalAccessTemplate.ca-1' -Value 'This tenant does not have the required license for this standard.' -LicenseAvailable $false
            script:New-ReportRow -RowKey 'standards.DefenderCompliancePolicy' -Value $IntuneMissing -LicenseAvailable $false
            script:New-ReportRow -RowKey 'standards.DeployCheckChromeExtension' -Value $IntuneMissing -LicenseAvailable $false
        )
    }
}

Describe 'Drift on a tenant without the licences its standards need' {
    BeforeEach {
        $script:DriftRows = @(
            [pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'standards_DefenderCompliancePolicy'; StandardName = 'standards.DefenderCompliancePolicy'; Status = 'Denied' }
            [pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'standards_DeployCheckChromeExtension'; StandardName = 'standards.DeployCheckChromeExtension'; Status = 'Denied' }
            [pscustomobject]@{ PartitionKey = $script:Tenant; RowKey = 'standards_ConditionalAccessTemplate_ca-1'; StandardName = 'standards.ConditionalAccessTemplate.ca-1'; Status = 'New' }
        )
        Mock Get-CIPPAzDataTableEntity {
            if ($TableName -eq 'tenantDrift') { return $script:DriftRows }
            if ($TableName -eq 'CippStandardsReports') { return $script:ReportRows }
            if ($TableName -eq 'Config') { return [pscustomobject]@{ Value = 'cipp.example.com' } }
            switch -Wildcard ($Filter) {
                '*StandardsTemplateV2*' { return @($script:DriftTemplate) }
                "*'CATemplate'*" { return @([pscustomobject]@{ PartitionKey = 'CATemplate'; RowKey = 'ca-1'; GUID = 'ca-1'; JSON = '{"displayName":"Require MFA for admins"}' }) }
                default { return @() }
            }
        }
        Mock Get-TenantGroups { @() }
        Mock Get-CIPPTenantLookup { @{} }
        Mock Test-CIPPStandardLicense { $false }
        Mock Add-CIPPAzDataTableEntity { }
        Mock Remove-CIPPAzDataTableEntity { }
        Mock Write-LogMessage { }
        Mock New-CIPPAlertTemplate { $script:EmailData = $Data; @{ title = 't'; htmlcontent = 'h' } }
        Mock Send-CIPPAlert { }
        $script:EmailData = $null
    }

    It 'counts no pending or denied deviations in alignment' {
        $script:ReportRows = @(script:New-UnlicensedRows) + @(script:New-ReportRow -RowKey 'standards.AuditLog' -Value $true -LicenseAvailable $true)

        $Alignment = @(Get-CIPPTenantAlignment -TenantFilter $script:Tenant)[0]

        $Alignment.LicenseMissingStandards | Should -Be 3
        $Alignment.NonCompliantStandards | Should -Be 0
        $Alignment.PendingDeviationsCount | Should -Be 0
        $Alignment.DeniedDeviationsCount | Should -Be 0
    }

    It 'lists them only as licence missing in drift, even when previously denied' {
        $script:ReportRows = @(script:New-UnlicensedRows) + @(script:New-ReportRow -RowKey 'standards.AuditLog' -Value $true -LicenseAvailable $true)

        $Drift = @(Get-CIPPDrift -TenantFilter $script:Tenant)[0]

        $Drift.newDeviationsCount | Should -Be 0
        $Drift.currentDeviationsCount | Should -Be 0
        $Drift.deniedDeviationsCount | Should -Be 0
        $Drift.licenseMissingDeviationsCount | Should -Be 3
    }

    It 'sends no drift email' {
        $script:ReportRows = @(script:New-UnlicensedRows) + @(script:New-ReportRow -RowKey 'standards.AuditLog' -Value $true -LicenseAvailable $true)

        $null = Push-CippDriftManagement -Item @{ Tenant = $script:Tenant }

        Should -Invoke Send-CIPPAlert -Times 0 -Exactly
    }

    It 'still emails a real deviation, without the unlicensed standards in it' {
        $script:ReportRows = @(script:New-UnlicensedRows) + @(script:New-ReportRow -RowKey 'standards.AuditLog' -Value $false -LicenseAvailable $true)

        $null = Push-CippDriftManagement -Item @{ Tenant = $script:Tenant }

        Should -Invoke Send-CIPPAlert -ParameterFilter { $Type -eq 'email' } -Times 1 -Exactly
        @($script:EmailData).Count | Should -Be 1
        @($script:EmailData)[0].Standard | Should -BeExactly 'standards.AuditLog'
    }
}
