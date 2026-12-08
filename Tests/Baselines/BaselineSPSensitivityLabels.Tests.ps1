# SPSensitivityLabels is a single-file definition: the REAL definition runs through the REAL
# engine against a mocked SPOTenant cache row, and the SPOTenant executor against a mocked
# Set-CIPPSPOTenant.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Write-LogMessage { param($API, $tenant, $message, $Sev, $LogData) }
    function Set-CippBaselineRunContext { param($RunId) }
    function Update-CippQueueEntry { param($RowKey, $Status, $Name) }
    function Get-CippTable { param($tablename) @{} }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value" }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Remove-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Add-CIPPBaselineHistoryEvent { param($TenantFilter, $Standard, $Mode, $TriggeredBy, $Outcome, $Detail, $RunId, $Remediated) }
    function Set-CIPPBaselineResult { param($Result, $Prior, $RunId, $Detail) }
    function Send-CIPPBaselineAlert { param($Result) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }
    function Get-CIPPBaselineDefinition { param($Name) }
    function Wait-CIPPBaselineCacheReady { param($TenantFilter, $Definition, $RunId) $false }
    function Set-CIPPDBCacheSPOTenant { param($TenantFilter) }
    function Invoke-CIPPBaselineSPOTenant { param($Remediate, $TenantFilter, $Current) }
    function Get-CIPPSPOTenant { param($TenantFilter) }
    function Set-CIPPSPOTenant { [CmdletBinding()] param([Parameter(ValueFromPipeline = $true)]$InputObject, $Properties, $MethodName, $MethodParameters, [switch]$UseCertificate) process { } }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Get-CIPPBaselineCommand.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Expand-CIPPBaselineToken.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Invoke-CIPPBaselineStandard.ps1')

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:Definition = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/SharePoint Standards/SPSensitivityLabels.json') -Raw | ConvertFrom-Json
    # SharePoint rejects the Learn spelling (EnableSensitivityLabelforPDF) as "Field or property ... does not exist".
    $script:WriteNames = @('EnableAIPIntegration', 'EnableSensitivityLabelForPDF', 'EnableSensitivityLabelForOneNote', 'EnableSensitivityLabelForVideoFiles', 'DisableDocumentLibraryDefaultLabeling')

    function New-EngineItem {
        param($Variables)
        @{
            TenantFilter = $script:Tenant; Standard = 'SPSensitivityLabels'; BaseName = 'SPSensitivityLabels'
            Variables = $Variables; Tiers = @(); AlertEnabled = $false; RemediateEnabled = $true
        }
    }
    # The pickers save {label, value} wrappers.
    function New-Pick { param($Label, $Value) [PSCustomObject]@{ label = $Label; value = $Value } }
    # The SPOTenant cache row as read live on 2026-12-07: capital "For", booleans.
    function New-CachedTenant {
        param([bool]$Aip = $true, [bool]$Pdf = $false, [bool]$OneNote = $false, [bool]$Video = $false, [bool]$NoLibraryDefault = $false)
        [PSCustomObject]@{
            EnableAIPIntegration                  = $Aip
            EnableSensitivityLabelForPDF          = $Pdf
            EnableSensitivityLabelForOneNote      = $OneNote
            EnableSensitivityLabelForVideoFiles   = $Video
            DisableDocumentLibraryDefaultLabeling = $NoLibraryDefault
            SharingCapability                     = 1
        } | ConvertTo-Json | ConvertFrom-Json
    }
}

Describe 'SPSensitivityLabels definition' {
    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Get-CIPPAzDataTableEntity { @() }
        Mock Set-CIPPBaselineResult { }
        Mock Add-CIPPBaselineHistoryEvent { }
        Mock Send-CIPPBaselineAlert { }
        Mock Write-LogMessage { }
        Mock Invoke-CIPPBaselineSPOTenant { }
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ SHAREPOINTSTANDARD = $true; RMS_S_PREMIUM = $true } }
    }

    Context 'grading' {
        It 'grades only EnableAIPIntegration when every optional setting is left at Do not change' {
            Mock New-CIPPDbRequest { New-CachedTenant -Pdf $true -NoLibraryDefault $true }
            $Variables = [PSCustomObject]@{
                EnableSensitivityLabelForPDF          = (New-Pick 'Do not change' '')
                DisableDocumentLibraryDefaultLabeling = (New-Pick 'Do not change' '')
            }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem $Variables) -Mode 'compare'
            $Result.Compliant | Should -BeTrue
            @($Result.ExpectedValue.PSObject.Properties.Name) | Should -Be @('EnableAIPIntegration')
        }

        It 'grades EnableAIPIntegration off as drift even with nothing else picked' {
            Mock New-CIPPDbRequest { New-CachedTenant -Aip $false }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{})) -Mode 'compare'
            $Result.Compliant | Should -BeFalse
            @($Result.Diff).Property | Should -Be @('EnableAIPIntegration')
        }

        It 'reports drift on the one picked setting that differs and on no other' {
            Mock New-CIPPDbRequest { New-CachedTenant -Pdf $false -OneNote $true }
            $Variables = [PSCustomObject]@{
                EnableSensitivityLabelForPDF     = (New-Pick 'On' $true)
                EnableSensitivityLabelForOneNote = (New-Pick 'On' $true)
            }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem $Variables) -Mode 'compare'
            $Result.Compliant | Should -BeFalse
            @($Result.Diff).Property | Should -Be @('EnableSensitivityLabelForPDF')
        }

        It 'grades Off as a real value, not as Do not change' {
            Mock New-CIPPDbRequest { New-CachedTenant -Video $true }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{ EnableSensitivityLabelForVideoFiles = (New-Pick 'Off' $false) })) -Mode 'compare'
            $Result.ExpectedValue.EnableSensitivityLabelForVideoFiles | Should -BeExactly $false
            @($Result.Diff).Property | Should -Be @('EnableSensitivityLabelForVideoFiles')
        }

        It 'grades library default labels <Pick> against a tenant with DisableDocumentLibraryDefaultLabeling <Cached>' -ForEach @(
            @{ Pick = 'Allow'; Cached = $false; Compliant = $true }
            @{ Pick = 'Allow'; Cached = $true; Compliant = $false }
            @{ Pick = 'Block'; Cached = $true; Compliant = $true }
            @{ Pick = 'Block'; Cached = $false; Compliant = $false }
        ) {
            $Option = @($script:Definition.variables.DisableDocumentLibraryDefaultLabeling.options).Where({ $_.label -eq $Pick })[0]
            $script:Cached = $Cached
            Mock New-CIPPDbRequest { New-CachedTenant -NoLibraryDefault $script:Cached }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{ DisableDocumentLibraryDefaultLabeling = $Option })) -Mode 'compare'
            $Result.ExpectedValue.DisableDocumentLibraryDefaultLabeling | Should -BeExactly ($Pick -eq 'Block')
            $Result.Compliant | Should -Be $Compliant
        }

        It 'reports No Data rather than drift when the SPOTenant cache is empty' {
            Mock New-CIPPDbRequest { @() }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{})) -Mode 'compare'
            $Result.Compliant | Should -BeFalse
            $Result.Outcome | Should -Not -Be 'Drift'
        }
    }

    Context 'licence' {
        It 'skips a tenant with SharePoint but no sensitivity label licence, without writing' {
            Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ SHAREPOINTSTANDARD = $true; RMS_S_ENTERPRISE = $true } }
            Mock New-CIPPDbRequest { New-CachedTenant -Aip $false }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{})) -Mode 'run'
            $Result.Status | Should -Be 'Skipped - No License'
            Should -Invoke Invoke-CIPPBaselineSPOTenant -Times 0 -Exactly
        }

        It 'grades a tenant with SharePoint and MIP_S_CLP1' {
            Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ SHAREPOINTENTERPRISE = $true; MIP_S_CLP1 = $true } }
            Mock New-CIPPDbRequest { New-CachedTenant }
            (Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{})) -Mode 'compare').Compliant | Should -BeTrue
        }
    }

    Context 'remediation' {
        It 'writes every picked setting under the exact name SharePoint accepts' {
            Mock New-CIPPDbRequest { New-CachedTenant -Aip $false }
            $Variables = [PSCustomObject]@{
                EnableSensitivityLabelForPDF          = (New-Pick 'On' $true)
                EnableSensitivityLabelForOneNote      = (New-Pick 'On' $true)
                EnableSensitivityLabelForVideoFiles   = (New-Pick 'Off' $false)
                DisableDocumentLibraryDefaultLabeling = (New-Pick 'Allow' $false)
            }
            $Result = Invoke-CIPPBaselineStandard -Item (New-EngineItem $Variables) -Mode 'run'
            $Result.Remediated | Should -BeTrue
            Should -Invoke Invoke-CIPPBaselineSPOTenant -Times 1 -Exactly -ParameterFilter {
                $Names = @($Remediate.properties.PSObject.Properties.Name)
                $Names.Count -eq 5 -and
                @($script:WriteNames.Where({ $Names -cnotcontains $_ })).Count -eq 0 -and
                $Remediate.properties.EnableAIPIntegration -eq $true -and
                $Remediate.properties.EnableSensitivityLabelForPDF -eq $true -and
                $Remediate.properties.EnableSensitivityLabelForOneNote -eq $true -and
                $Remediate.properties.EnableSensitivityLabelForVideoFiles -is [bool] -and $Remediate.properties.EnableSensitivityLabelForVideoFiles -eq $false -and
                $Remediate.properties.DisableDocumentLibraryDefaultLabeling -is [bool] -and $Remediate.properties.DisableDocumentLibraryDefaultLabeling -eq $false
            }
        }

        It 'leaves a Do not change setting out of the write' {
            Mock New-CIPPDbRequest { New-CachedTenant -Pdf $false }
            $Variables = [PSCustomObject]@{
                EnableSensitivityLabelForPDF          = (New-Pick 'On' $true)
                DisableDocumentLibraryDefaultLabeling = (New-Pick 'Do not change' '')
            }
            $null = Invoke-CIPPBaselineStandard -Item (New-EngineItem $Variables) -Mode 'run'
            Should -Invoke Invoke-CIPPBaselineSPOTenant -Times 1 -Exactly -ParameterFilter {
                ($Remediate.properties.PSObject.Properties.Name -join ',') -ceq 'EnableAIPIntegration,EnableSensitivityLabelForPDF' -and
                (ConvertTo-Json -Compress -InputObject $Remediate) -notmatch '%'
            }
        }

        It 'does not write when the tenant already complies' {
            Mock New-CIPPDbRequest { New-CachedTenant -Pdf $true }
            $null = Invoke-CIPPBaselineStandard -Item (New-EngineItem ([PSCustomObject]@{ EnableSensitivityLabelForPDF = (New-Pick 'On' $true) })) -Mode 'run'
            Should -Invoke Invoke-CIPPBaselineSPOTenant -Times 0 -Exactly
        }

        It 'names the shared SharePoint tenant object so its write is serialised with the other SharePoint standards' {
            $script:Definition.writeTarget | Should -BeExactly 'spoTenant'
        }
    }
}

Describe 'SPOTenant executor wire shape for the label settings' {
    BeforeAll {
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineSPOTenant.ps1')
    }

    It 'hands Set-CIPPSPOTenant one call with Booleans under the exact names' {
        Mock Get-CIPPSPOTenant { [PSCustomObject]@{ _ObjectIdentity_ = 'id'; TenantFilter = $script:Tenant } }
        Mock Set-CIPPSPOTenant { }
        $Spec = '{"executor":"SPOTenant","properties":{"EnableAIPIntegration":true,"EnableSensitivityLabelForPDF":true,"DisableDocumentLibraryDefaultLabeling":false}}' | ConvertFrom-Json
        Invoke-CIPPBaselineSPOTenant -Remediate $Spec -TenantFilter $script:Tenant -Current $null
        Should -Invoke Set-CIPPSPOTenant -Times 1 -Exactly -ParameterFilter {
            $Properties.Count -eq 3 -and
            @($Properties.Keys) -ccontains 'EnableSensitivityLabelForPDF' -and
            $Properties['EnableAIPIntegration'] -is [bool] -and $Properties['EnableAIPIntegration'] -eq $true -and
            $Properties['DisableDocumentLibraryDefaultLabeling'] -is [bool] -and $Properties['DisableDocumentLibraryDefaultLabeling'] -eq $false
        }
    }
}
