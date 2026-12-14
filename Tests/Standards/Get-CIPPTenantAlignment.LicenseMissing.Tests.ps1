# Template standards (Conditional Access, Intune) record a missing licence with their own message and
# LicenseAvailable = $false, not the 'License Missing:' text Test-CIPPStandardLicense writes. Alignment
# classified those rows as Non-Compliant, so drift emailed them as new deviations every run.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Functions/Get-CIPPTenantAlignment.ps1'

    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Get-TenantGroups { param() }
    function Get-Tenants { param([switch]$IncludeErrors) }
    function Get-CIPPTenantLookup { param() }
    function Get-CIPPTenantDriftState { param($TenantFilter, $Lookup) }

    . $FunctionPath

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:LicenceText = 'This tenant does not have the required license for this standard.'

    $script:Template = [pscustomobject]@{
        RowKey = 'drift-1'
        GUID   = 'drift-1'
        JSON   = @{
            templateName = 'Drift'
            type         = 'drift'
            tenantFilter = @(@{ value = 'AllTenants'; type = 'Tenant' })
            standards    = @{
                ConditionalAccessTemplate = @(
                    @{ TemplateList = @{ value = 'ca-1'; label = 'Require MFA for admins' }; action = @(@{ value = 'Report' }) }
                )
                DisableGuests             = @{ action = @(@{ value = 'Report' }) }
                AuditLog                  = @{ action = @(@{ value = 'Report' }) }
            }
        } | ConvertTo-Json -Depth 10
    }

    function script:New-ReportRow {
        param([string]$RowKey, $Value, $LicenseAvailable, [switch]$NoLicenseColumn)
        $Row = [ordered]@{
            PartitionKey  = $script:Tenant
            RowKey        = $RowKey
            Value         = $Value
            TimeStamp     = [datetimeoffset]::UtcNow
            CurrentValue  = ''
            ExpectedValue = ''
        }
        if (-not $NoLicenseColumn) { $Row.LicenseAvailable = $LicenseAvailable }
        [pscustomobject]$Row
    }

    function script:Get-Detail {
        param($Result, [string]$StandardName)
        foreach ($Item in $Result.ComparisonDetails) { if ($Item.StandardName -eq $StandardName) { return $Item } }
    }
}

Describe 'Get-CIPPTenantAlignment licence classification' {
    BeforeEach {
        Mock -CommandName Get-TenantGroups -MockWith { @() }
        Mock -CommandName Get-CIPPTenantLookup -MockWith { @{} }
        Mock -CommandName Get-CIPPTenantDriftState -MockWith { @{ States = @{} } }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
            switch -Wildcard ($Filter) {
                "*StandardsTemplateV2*" { return @($script:Template) }
                "*'CATemplate'*" { return @([pscustomobject]@{ RowKey = 'ca-1'; GUID = 'ca-1'; Package = $null }) }
                "PartitionKey eq '$($script:Tenant)'" { return $script:Rows }
                default { return @() }
            }
        }
    }

    It 'treats a template standard stored with LicenseAvailable false as License Missing, not drift' {
        $script:Rows = @(
            script:New-ReportRow -RowKey 'standards.ConditionalAccessTemplate.ca-1' -Value $script:LicenceText -LicenseAvailable $false
            script:New-ReportRow -RowKey 'standards.DisableGuests' -Value $true -LicenseAvailable $true
            script:New-ReportRow -RowKey 'standards.AuditLog' -Value $true -LicenseAvailable $true
        )

        $Result = @(Get-CIPPTenantAlignment -TenantFilter $script:Tenant)[0]

        (script:Get-Detail $Result 'standards.ConditionalAccessTemplate.ca-1').ComplianceStatus | Should -BeExactly 'License Missing'
        $Result.LicenseMissingStandards | Should -Be 1
        $Result.NonCompliantStandards | Should -Be 0
        $Result.PendingDeviationsCount | Should -Be 0
    }

    It 'still reports a licensed standard that is out of line as Non-Compliant' {
        $script:Rows = @(
            script:New-ReportRow -RowKey 'standards.ConditionalAccessTemplate.ca-1' -Value 'Policy differs' -LicenseAvailable $true
            script:New-ReportRow -RowKey 'standards.DisableGuests' -Value $true -LicenseAvailable $true
            script:New-ReportRow -RowKey 'standards.AuditLog' -Value $true -LicenseAvailable $true
        )

        $Result = @(Get-CIPPTenantAlignment -TenantFilter $script:Tenant)[0]

        (script:Get-Detail $Result 'standards.ConditionalAccessTemplate.ca-1').ComplianceStatus | Should -BeExactly 'Non-Compliant'
        $Result.PendingDeviationsCount | Should -Be 1
    }

    It 'keeps compliant results compliant even when the licence flag is false' {
        $script:Rows = @(
            script:New-ReportRow -RowKey 'standards.ConditionalAccessTemplate.ca-1' -Value $true -LicenseAvailable $false
            script:New-ReportRow -RowKey 'standards.DisableGuests' -Value $true -LicenseAvailable $true
            script:New-ReportRow -RowKey 'standards.AuditLog' -Value $true -LicenseAvailable $true
        )

        $Result = @(Get-CIPPTenantAlignment -TenantFilter $script:Tenant)[0]

        (script:Get-Detail $Result 'standards.ConditionalAccessTemplate.ca-1').ComplianceStatus | Should -BeExactly 'Compliant'
    }

    It 'classifies rows written before the licence column existed by their text alone' {
        $script:Rows = @(
            script:New-ReportRow -RowKey 'standards.ConditionalAccessTemplate.ca-1' -Value 'Policy differs' -NoLicenseColumn
            script:New-ReportRow -RowKey 'standards.DisableGuests' -Value 'License Missing: This tenant is not licensed for the following capabilities: AAD_PREMIUM' -NoLicenseColumn
            script:New-ReportRow -RowKey 'standards.AuditLog' -Value $true -NoLicenseColumn
        )

        $Result = @(Get-CIPPTenantAlignment -TenantFilter $script:Tenant)[0]

        (script:Get-Detail $Result 'standards.ConditionalAccessTemplate.ca-1').ComplianceStatus | Should -BeExactly 'Non-Compliant'
        (script:Get-Detail $Result 'standards.DisableGuests').ComplianceStatus | Should -BeExactly 'License Missing'
        (script:Get-Detail $Result 'standards.AuditLog').ComplianceStatus | Should -BeExactly 'Compliant'
    }
}
