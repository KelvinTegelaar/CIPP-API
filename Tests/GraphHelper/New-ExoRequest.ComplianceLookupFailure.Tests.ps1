# When saving the tenant's compliance address fails, New-ExoRequest must stop with the reason instead of returning nothing:
# its callers read nothing as "no objects" or as a successful write. One caller of each kind, with the real helper.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Modules = Join-Path $BackendRoot 'Modules'
    $Security = Join-Path $Modules 'CIPPHTTP/Public/Entrypoints/HTTP Functions/Security'
    Add-Type -Path (Join-Path $BackendRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') -ErrorAction Stop

    function Get-AuthorisedRequest { param($TenantID) $true }
    function Get-GraphToken { param($Tenantid, $scope, [switch]$AsApp, [switch]$UseCertificate) @{ Authorization = 'Bearer t' } }
    function Get-Tenants { param([switch]$IncludeErrors, $TenantFilter) [pscustomobject]@{ customerId = 'tid'; defaultDomainName = 'contoso.example'; initialDomainName = 'contoso.onmicrosoft.com' } }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-CIPPTable { param($tablename) @{ TableName = $tablename } }
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) if ($script:SaveFails) { throw "Storage could not authenticate the request.`nContent: SYNTHETIC_REQUEST_SIGNATURE" } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter, $Property) [pscustomobject]@{ JSON = '{"Name":"Finance DLP","RuleParams":[{"Name":"Finance Rule"}]}' } }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value" }
    function Write-Information { param($MessageData) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    function Get-NormalizedError { param($Message) "$Message" }
    function Test-CIPPStandardLicense { param($StandardName, $TenantFilter, $Preset, [switch]$SkipLog) $true }
    function Add-CIPPDbItem { param($TenantFilter, $Type, $Data, [switch]$AddCount, [switch]$ClearOnEmpty) }
    function Set-CIPPStandardsCompareField { param($FieldName, $CurrentValue, $ExpectedValue, $TenantFilter) }
    function Write-StandardsAlert { param($message, $object, $tenant, $standardName, $standardId) }
    function Invoke-CIPPRestMethod {
        param($Uri, $Method, $Body, $Headers, $ContentType, $ResponseHeadersVariable, $MaximumRedirection, [switch]$SkipHttpErrorCheck, $StatusCodeVariable, $TimeoutSec)
        if ($null -ne $MaximumRedirection) {
            Set-Variable -Name $ResponseHeadersVariable -Scope 1 -Value @{ Location = 'https://nam12b.ps.compliance.protection.outlook.com/adminapi/beta/tid/EXOBanner' }
            return
        }
        $Cmdlet = ($Body | ConvertFrom-Json).CmdletInput.CmdletName
        $script:Sent.Add($Cmdlet)
        $Value = switch ($Cmdlet) {
            'Get-Label' { @([pscustomobject]@{ Name = 'Confidential'; DisplayName = 'Confidential'; Guid = 'g1'; ImmutableId = 'i1' }) }
            'Get-DlpSensitiveInformationType' { @([pscustomobject]@{ Name = 'Finance'; Publisher = 'Contoso'; RulePackId = 'pack-1'; Type = 'Entity' }) }
            default { @() }
        }
        [pscustomobject]@{ value = $Value }
    }

    . (Join-Path $Modules 'CIPPCore/Public/GraphHelper/New-ExoRequest.ps1')
    foreach ($File in 'Get-CIPPSensitivityLabelField', 'ConvertTo-CIPPSensitivityLabelParams', 'Format-CIPPCompliancePolicyParams', 'ConvertTo-CIPPExoHashtable', 'Set-CIPPSensitivityLabel', 'Compare-CIPPDlpCompliancePolicy', 'ConvertFrom-CIPPDlpTemplateEntity', 'Resolve-CIPPDlpTemplate', 'Get-CIPPDlpTemplateRequirement') {
        . (Join-Path $Modules "CIPPCore/Public/$File.ps1")
    }
    . (Join-Path $Security 'Compliance-DLP/Invoke-RemoveDlpCompliancePolicy.ps1')
    . (Join-Path $Security 'Compliance-Retention/Invoke-RemoveRetentionCompliancePolicy.ps1')
    . (Join-Path $Security 'Compliance-SensitivityLabel/Invoke-RemoveSensitivityLabel.ps1')
    . (Join-Path $Security 'Compliance-SIT/Invoke-RemoveSensitiveInfoType.ps1')
    . (Join-Path $Security 'Compliance-SensitivityLabel/Invoke-ListSensitivityLabel.ps1')
    . (Join-Path $Modules 'CIPPBaselines/Public/Executors/Invoke-CIPPBaselineQuarantineRequestAlert.ps1')
    . (Join-Path $Modules 'CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineDlpCompliancePolicyTemplateState.ps1')
    . (Join-Path $Modules 'CIPPDB/Public/DBCache/Set-CIPPDBCacheExoLabels.ps1')
    . (Join-Path $Modules 'CIPPStandards/Public/Standards/Invoke-CIPPStandardQuarantineRequestAlert.ps1')

    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    function New-TestRequest {
        param($Endpoint, $Body = @{}, $Query = @{})
        [pscustomobject]@{ Params = @{ CIPPEndpoint = $Endpoint }; Headers = @{}; Body = [pscustomobject]$Body; Query = [pscustomobject]$Query }
    }
    $script:Reason = '*Could not save the Microsoft Purview address for contoso.example. Check CIPP storage and try again.*'
}

Describe 'Callers of New-ExoRequest -Compliance when the compliance address cannot be saved' {
    BeforeEach {
        # The workers run with the default preference; Invoke-CippTests.ps1 sets Stop, which would hide the defect.
        $ErrorActionPreference = 'Continue'
        $script:Sent = [System.Collections.Generic.List[string]]::new()
        Mock Write-LogMessage { }
        Mock Add-CIPPDbItem { }
    }

    Context 'the helper' {
        It 'stops with the reason and sends nothing' {
            $script:SaveFails = $true
            { New-ExoRequest -tenantid 'contoso.example' -cmdlet 'Get-Label' -Compliance } | Should -Throw $script:Reason
            $script:Sent.Count | Should -Be 0
        }

        It 'sends to the regional address and returns the result when the save works' {
            $script:SaveFails = $false
            (New-ExoRequest -tenantid 'contoso.example' -cmdlet 'Get-Label' -Compliance).Name | Should -Be 'Confidential'
            @($script:Sent) | Should -Be @('Get-Label')
        }
    }

    Context 'action endpoints' {
        It '<Endpoint> answers 500 with the reason and sends nothing, and still deletes when the save works' -ForEach @(
            @{ Endpoint = 'RemoveDlpCompliancePolicy'; Sent = @('Remove-DlpCompliancePolicy') }
            @{ Endpoint = 'RemoveRetentionCompliancePolicy'; Sent = @('Remove-RetentionCompliancePolicy') }
            @{ Endpoint = 'RemoveSensitivityLabel'; Sent = @('Remove-Label') }
            @{ Endpoint = 'RemoveSensitiveInfoType'; Sent = @('Get-DlpSensitiveInformationType', 'Remove-DlpSensitiveInformationTypeRulePackage') }
        ) {
            $Request = New-TestRequest -Endpoint $Endpoint -Body @{ tenantFilter = 'contoso.example'; Identity = 'Finance' }
            $script:SaveFails = $true
            $Failed = & "Invoke-$Endpoint" -Request $Request -TriggerMetadata $null
            $Failed.StatusCode | Should -Be 500
            $Failed.Body.Results | Should -BeLike "Failed to delete*Finance - $($script:Reason)"
            $script:Sent.Count | Should -Be 0

            $script:SaveFails = $false
            $Done = & "Invoke-$Endpoint" -Request $Request -TriggerMetadata $null
            $Done.StatusCode | Should -Be 200
            $Done.Body.Results | Should -BeLike 'Deleted*Finance'
            @($script:Sent) | Should -Be $Sent
        }
    }

    Context 'list endpoints' {
        It 'Invoke-ListSensitivityLabel answers 500 instead of an empty list, and lists when the save works' {
            $Request = New-TestRequest -Endpoint 'ListSensitivityLabel' -Query @{ tenantFilter = 'contoso.example' }
            $script:SaveFails = $true
            $Failed = Invoke-ListSensitivityLabel -Request $Request -TriggerMetadata $null
            $Failed.StatusCode | Should -Be 500
            "$($Failed.Body)" | Should -Not -Match 'SYNTHETIC_REQUEST_SIGNATURE'
            "$($Failed.Body)" | Should -BeLike $script:Reason

            $script:SaveFails = $false
            $Done = Invoke-ListSensitivityLabel -Request $Request -TriggerMetadata $null
            $Done.StatusCode | Should -Be 200
            @($Done.Body.Name) | Should -Be @('Confidential')
        }
    }

    Context 'shared deploy helpers' {
        It 'Set-CIPPSensitivityLabel reports that it could not deploy instead of "Created", and creates when the save works' {
            $Template = [pscustomobject]@{ Name = 'Finance'; DisplayName = 'Finance'; Tooltip = 'Finance data' }
            $script:SaveFails = $true
            Set-CIPPSensitivityLabel -TenantFilter 'contoso.example' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy sensitivity label 'Finance'*$($script:Reason)"
            $script:Sent.Count | Should -Be 0

            $script:SaveFails = $false
            Set-CIPPSensitivityLabel -TenantFilter 'contoso.example' -Template $Template -APIName 'Test' | Should -BeLike "Created sensitivity label 'Finance'*"
            @($script:Sent) | Should -Be @('Get-Label', 'New-Label')
        }
    }

    Context 'baseline executors' {
        It 'Invoke-CIPPBaselineQuarantineRequestAlert fails with the reason instead of reporting a write, and writes when the save works' {
            $Remediate = [pscustomobject]@{ notifyUser = 'alerts@contoso.example' }
            $script:SaveFails = $true
            { Invoke-CIPPBaselineQuarantineRequestAlert -Remediate $Remediate -TenantFilter 'contoso.example' -Current $null } | Should -Throw "QuarantineRequestAlert: could not read the existing alert: $($script:Reason)"
            $script:Sent.Count | Should -Be 0

            $script:SaveFails = $false
            Invoke-CIPPBaselineQuarantineRequestAlert -Remediate $Remediate -TenantFilter 'contoso.example' -Current $null
            @($script:Sent) | Should -Be @('Get-ProtectionAlert', 'New-ProtectionAlert')
        }
    }

    Context 'baseline prepare hooks' {
        It 'the DLP template hook reports the reason, as it already did through -ErrorAction Stop' {
            $script:SaveFails = $true
            $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'guid-1' } }) -TenantFilter 'contoso.example'
            $Prepared.Current | Should -BeNullOrEmpty
            $Prepared.NoDataReason | Should -BeLike "Could not compare DLP policy 'Finance DLP': $($script:Reason)"
            $script:Sent.Count | Should -Be 0
        }
    }

    Context 'cache collectors' {
        It 'Set-CIPPDBCacheExoLabels leaves the cache alone instead of storing an empty label list, and caches when the save works' {
            $script:SaveFails = $true
            Set-CIPPDBCacheExoLabels -TenantFilter 'contoso.example'
            Should -Invoke Add-CIPPDbItem -Times 0 -Exactly
            Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -like "Failed to cache compliance labels: $($script:Reason)" }

            $script:SaveFails = $false
            Set-CIPPDBCacheExoLabels -TenantFilter 'contoso.example'
            Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoLabels' -and @($Data).Count -eq 1 }
            Should -Invoke Add-CIPPDbItem -Times 1 -Exactly -ParameterFilter { $Type -eq 'ExoLabelPolicies' }
        }
    }

    Context 'classic standards' {
        It 'Invoke-CIPPStandardQuarantineRequestAlert logs that it could not read the alert instead of "Successfully created", and creates when the save works' {
            $Settings = [pscustomobject]@{ remediate = $true; NotifyUser = 'alerts@contoso.example' }
            $script:SaveFails = $true
            Invoke-CIPPStandardQuarantineRequestAlert -Tenant 'contoso.example' -Settings $Settings
            Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Error' -and $message -like "Could not get the QuarantineRequestAlert state*$($script:Reason)" }
            Should -Invoke Write-LogMessage -Times 0 -Exactly -ParameterFilter { $message -like 'Successfully*' }
            $script:Sent.Count | Should -Be 0

            $script:SaveFails = $false
            Invoke-CIPPStandardQuarantineRequestAlert -Tenant 'contoso.example' -Settings $Settings
            Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -eq 'Successfully created Quarantine Request Alert' }
            @($script:Sent) | Should -Be @('Get-ProtectionAlert', 'New-ProtectionAlert', 'Get-ProtectionAlert')
        }
    }
}
