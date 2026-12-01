# The implementation guide CyberDrain ships with a managed baseline, read from its package.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    function Get-CippTable { param($tablename) @{ Context = $tablename } }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter) }
    function ConvertTo-CIPPODataFilterValue { param($Value) "$Value" }
    function Write-LogMessage { param($headers, $API, $message, $Sev) }
    function Invoke-ManagedBaselinesRequest { param($Path, $Method, $Query, $Body) }
    function Get-CIPPBaselineDefinition { }
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Standards/Invoke-ListManagedBaselineGuide.ps1')

    $Samples = Join-Path $BackendRoot 'Tests/Fixtures/ManagedBaselines'
    $script:Template = Get-Content (Join-Path $Samples 'template-sample-email-protection.json') -Raw | ConvertFrom-Json -Depth 100
    $script:Custom = Get-Content (Join-Path $Samples 'custom-package.json') -Raw | ConvertFrom-Json -Depth 100
    function New-GuideRequest { param($Query) [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListManagedBaselineGuide' }; Headers = @{}; Query = [pscustomobject]$Query } }
}

Describe 'Invoke-ListManagedBaselineGuide' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock Invoke-ManagedBaselinesRequest { $script:Template } -ParameterFilter { $Path -eq 'PartnerTemplate' }
        Mock Invoke-ManagedBaselinesRequest { [pscustomobject]@{ status = 'ready'; package = $script:Custom } } -ParameterFilter { $Path -eq 'PartnerRequest' }
        Mock Get-CIPPAzDataTableEntity {}
    }

    It 'returns the overview and every stage in the order of the baseline' {
        $Response = Invoke-ListManagedBaselineGuide -Request (New-GuideRequest @{ id = 'sample-email-protection' })

        $Response.StatusCode | Should -Be 200
        $Guide = $Response.Body.Results
        $Guide.name | Should -Be 'Sample - Email Protection'
        $Guide.version | Should -Be '1'
        $Guide.overview | Should -BeLike '*Before you start*'
        @($Guide.stages.name) | Should -Be @('Baseline', 'Hardening')
        $Guide.stages[1].guide | Should -BeLike '*Basic authentication*'
        @($Guide.stages[1].communications).Count | Should -Be 2
        $Guide.stages[1].communications[0].audience | Should -Be 'Client contact'
        Should -Invoke Invoke-ManagedBaselinesRequest -Times 1 -Exactly -ParameterFilter { $Path -eq 'PartnerTemplate' -and $Query.id -eq 'sample-email-protection' }
    }

    It 'lists the standards of a stage, with the name of the template or manual task behind a standard' {
        Mock Get-CIPPBaselineDefinition {
            [pscustomobject]@{ name = 'ConditionalAccessTemplate'; label = 'Conditional Access Template'; cat = 'Templates'; impact = 'High Impact'; impactColour = 'error'; instanceIdentity = 'TemplateList' }
            [pscustomobject]@{ name = 'SmartLockout'; label = 'Configure Smart Lockout'; cat = 'Entra (AAD) Standards'; impact = 'Medium Impact'; impactColour = 'warning' }
            [pscustomobject]@{ name = 'ManualTask'; label = 'Manual Task'; cat = 'Manual Tasks'; manual = [pscustomobject]@{ taskName = '%taskName%' } }
        }
        $script:Package = [pscustomobject]@{
            id       = 'ca'
            version  = 1
            Baseline = [pscustomobject]@{
                templateName        = 'CA'
                referencedTemplates = @([pscustomobject]@{ partition = 'CATemplate'; guid = 'guid-1'; displayName = 'Require MFA for admins' })
                stages              = @([pscustomobject]@{
                        name      = 'Baseline'
                        standards = @(
                            [pscustomobject]@{ standard = 'ConditionalAccessTemplate'; instance = 'ConditionalAccessTemplate#guid-1'; variables = [pscustomobject]@{ TemplateList = 'guid-1' } }
                            [pscustomobject]@{ standard = 'ConditionalAccessTemplate'; instance = 'ConditionalAccessTemplate#guid-2'; variables = [pscustomobject]@{ TemplateList = [pscustomobject]@{ label = 'Block legacy authentication'; value = 'guid-2' } } }
                            [pscustomobject]@{ standard = 'SmartLockout'; instance = 'SmartLockout'; variables = [pscustomobject]@{} }
                            [pscustomobject]@{ standard = 'ManualTask'; instance = 'ManualTask#1'; variables = [pscustomobject]@{ taskName = 'Review the admin accounts' } }
                        )
                    })
            }
        }
        Mock Invoke-ManagedBaselinesRequest { $script:Package } -ParameterFilter { $Path -eq 'PartnerTemplate' }

        $Standards = (Invoke-ListManagedBaselineGuide -Request (New-GuideRequest @{ id = 'ca' })).Body.Results.stages[0].standards

        $Standards.title | Should -Be @('Require MFA for admins', 'Block legacy authentication', '', 'Review the admin accounts')
        $Standards[0].label | Should -Be 'Conditional Access Template'
        $Standards[0].category | Should -Be 'Templates'
        $Standards[2].label | Should -Be 'Configure Smart Lockout'
        $Standards[2].impactColour | Should -Be 'warning'
    }

    It 'still lists the stages of a baseline that has no guide' {
        $Bare = $script:Template | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100
        $Bare.PSObject.Properties.Remove('Guide')
        Mock Invoke-ManagedBaselinesRequest { $Bare } -ParameterFilter { $Path -eq 'PartnerTemplate' }

        $Guide = (Invoke-ListManagedBaselineGuide -Request (New-GuideRequest @{ id = 'sample-email-protection' })).Body.Results

        $Guide.overview | Should -BeNullOrEmpty
        @($Guide.stages.name) | Should -Be @('Baseline', 'Hardening')
        @($Guide.stages[0].communications).Count | Should -Be 0
    }

    It 'finds the published baseline behind a baseline that was added' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = 'baseline-a'; ManagedId = 'sample-email-protection'; ManagedVersion = '0'; ManagedKind = 'template' } }

        $Guide = (Invoke-ListManagedBaselineGuide -Request (New-GuideRequest @{ GUID = 'baseline-a' })).Body.Results

        $Guide.importedVersion | Should -Be '0'
        Should -Invoke Invoke-ManagedBaselinesRequest -Times 1 -Exactly -ParameterFilter { $Path -eq 'PartnerTemplate' -and $Query.id -eq 'sample-email-protection' }
    }

    It 'reads the guide of a custom baseline from its request' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = 'baseline-c'; ManagedId = 'sample-custom'; ManagedVersion = '1'; ManagedKind = 'custom'; ManagedRequestId = 'request-9' } }

        $Guide = (Invoke-ListManagedBaselineGuide -Request (New-GuideRequest @{ GUID = 'baseline-c' })).Body.Results

        $Guide.name | Should -Be 'Sample - Custom Baseline'
        @($Guide.stages[0].communications).Count | Should -Be 1
        Should -Invoke Invoke-ManagedBaselinesRequest -Times 1 -Exactly -ParameterFilter { $Path -eq 'PartnerRequest' -and $Query.requestId -eq 'request-9' }
    }

    It 'refuses a baseline CyberDrain does not manage' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = 'baseline-d'; templateName = 'An ordinary baseline' } }

        $Response = Invoke-ListManagedBaselineGuide -Request (New-GuideRequest @{ GUID = 'baseline-d' })

        $Response.StatusCode | Should -Be 400
        Should -Invoke Invoke-ManagedBaselinesRequest -Times 0 -Exactly
    }

    It 'refuses a call that names no baseline' {
        (Invoke-ListManagedBaselineGuide -Request (New-GuideRequest @{})).StatusCode | Should -Be 400
    }
}
