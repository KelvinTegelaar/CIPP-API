# A community baseline import replaces the baseline's assignments with the file's, so a tenant-restricted
# caller may only import it when both the file's and the existing baseline's tenants are in their access.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) $script:Existing }
    function New-CIPPBaseline { param($Baseline, $User, $Source, $SHA, $SourcePath, [switch]$LocalChanges) [pscustomobject]@{ DeltaCount = 0 } }
    function Get-TenantGroups { @() }
    # $null means no signed-in caller, as on the scheduled sync.
    $script:CallerPermissions = $null
    function Get-CippRequestAllowedPermissions { , $script:CallerPermissions }
    function Get-CIPPTenantLookup { @{ 'mine.com' = @{ customerId = 'tenant-1' }; 'victim.com' = @{ customerId = 'tenant-2' } } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Baselines/Get-CIPPBaselineOutOfScopeAssignment.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Baselines/Import-CIPPBaselineTemplate.ps1')

    function Import-Baseline($Assigned) {
        $Baseline = [pscustomobject]@{ templateName = 'Hardening'; assignedTenants = @($Assigned); stages = @() }
        Import-CIPPBaselineTemplate -Baseline $Baseline -FullName 'owner/repo' -Branch 'main' -SHA 'new' -Path 'b.json'
    }
}

Describe 'Import-CIPPBaselineTemplate tenant scope' {
    BeforeEach {
        $script:Existing = $null
        $script:CippAllowedTenantsStorage = [System.Threading.AsyncLocal[object]]::new()
        $script:CippAllowedTenantsStorage.Value = @('tenant-1')
        Mock New-CIPPBaseline { [pscustomobject]@{ DeltaCount = 0 } }
    }
    AfterAll { $script:CippAllowedTenantsStorage = $null }

    It 'refuses a file assigned to a tenant outside the caller''s access' {
        { Import-Baseline @{ value = 'victim.com'; label = 'Victim' } } | Should -Throw -ExceptionType ([System.UnauthorizedAccessException])
        Should -Invoke New-CIPPBaseline -Times 0
    }

    It 'refuses an update to a baseline assigned outside the caller''s access' {
        $script:Existing = [pscustomobject]@{ RowKey = 'b1'; templateName = 'Hardening'; SHA = 'old'; assignedTo = '[{"value":"victim.com","label":"Victim"}]' }
        { Import-Baseline @{ value = 'Exported Template' } } | Should -Throw -ExceptionType ([System.UnauthorizedAccessException])
        Should -Invoke New-CIPPBaseline -Times 0
    }

    It 'imports the placeholder or the caller''s own tenants' {
        $null = Import-Baseline @(@{ value = 'Exported Template' }, @{ value = 'mine.com' })
        Should -Invoke New-CIPPBaseline -Times 1
    }

    It 'keeps the file''s assignments for an unrestricted caller' {
        $script:CippAllowedTenantsStorage.Value = $null
        $null = Import-Baseline @{ value = 'victim.com' }
        Should -Invoke New-CIPPBaseline -Times 1 -ParameterFilter { $Baseline.assignedTenants.value -eq 'victim.com' }
    }
}

Describe 'Import-CIPPBaselineTemplate update' {
    BeforeEach {
        $script:CippAllowedTenantsStorage = $null
        $script:Saved = $null
        $script:Existing = [pscustomobject]@{
            RowKey               = 'b1'
            templateName         = 'Hardening'
            SHA                  = 'old'
            assignedTo           = '[{"label":"Mine","value":"mine.com","type":"Tenant"}]'
            excludedTo           = '[{"label":"Other","value":"other.com","type":"Tenant"}]'
            alertEmails          = 'ops@example.com'
            alertWebhookUrl      = 'https://example.com/hook'
            disableAlerts        = $true
            disableScheduledRuns = $true
        }
        Mock New-CIPPBaseline { $script:Saved = $Baseline; [pscustomobject]@{ DeltaCount = 0 } }
    }

    It 'keeps the assignments when the file carries only the placeholder' {
        $null = Import-Baseline @{ value = 'Exported Template' }
        $script:Saved.GUID | Should -Be 'b1'
        $script:Saved.assignedTenants.value | Should -Be 'mine.com'
    }

    It 'keeps the exclusions, alerts and schedule hold' {
        $null = Import-Baseline @{ value = 'Exported Template' }
        $script:Saved.excludedTenants.value | Should -Be 'other.com'
        $script:Saved.alertEmails | Should -Be 'ops@example.com'
        $script:Saved.alertWebhookUrl | Should -Be 'https://example.com/hook'
        $script:Saved.disableAlerts | Should -BeTrue
        $script:Saved.disableScheduledRuns | Should -BeTrue
    }

    It 'takes the file''s assignments when it names tenants' {
        $null = Import-Baseline @{ value = 'victim.com' }
        $script:Saved.assignedTenants.value | Should -Be 'victim.com'
    }

    It 'keeps the assignments when the file has none or a plain-string placeholder' -ForEach @(
        @{ Assigned = $null }, @{ Assigned = 'Exported Template' }
    ) {
        $null = Import-Baseline $Assigned
        $script:Saved.assignedTenants.value | Should -Be 'mine.com'
    }

    It 'asks for real tenants only while the baseline has none' {
        Import-Baseline @{ value = 'Exported Template' } | Should -Not -Match 'Assign it to real tenants'
        $script:Existing.assignedTo = '[{"label":"Exported Template","value":"Exported Template","type":"Tenant"}]'
        Import-Baseline @{ value = 'Exported Template' } | Should -Match 'Assign it to real tenants'
    }
}

Describe 'Import-CIPPBaselineTemplate without the baselines permission' {
    BeforeEach {
        $script:CippAllowedTenantsStorage = $null
        $script:Existing = $null
        $script:Saved = $null
        $script:CallerPermissions = @('CIPP.TemplateLibrary.ReadWrite', 'Tenant.Baselines.Read')
        Mock New-CIPPBaseline { $script:Saved = $Baseline; [pscustomobject]@{ DeltaCount = 0 } }
    }
    AfterAll { $script:CallerPermissions = $null }

    It 'imports a new baseline unassigned even when the file names tenants' {
        $null = Import-Baseline @{ value = 'victim.com'; label = 'Victim' }
        @($script:Saved.assignedTenants).Count | Should -Be 1
        $script:Saved.assignedTenants.value | Should -Be 'Exported Template'
    }

    It 'refuses to update a baseline that is assigned to tenants' {
        $script:Existing = [pscustomobject]@{ RowKey = 'b1'; templateName = 'Hardening'; SHA = 'old'; assignedTo = '[{"value":"mine.com","label":"Mine"}]' }
        { Import-Baseline @{ value = 'Exported Template' } } | Should -Throw -ExceptionType ([System.UnauthorizedAccessException])
        Should -Invoke New-CIPPBaseline -Times 0
    }

    It 'updates a baseline that is still unassigned and leaves it unassigned' {
        $script:Existing = [pscustomobject]@{ RowKey = 'b1'; templateName = 'Hardening'; SHA = 'old'; assignedTo = '[{"value":"Exported Template","label":"Exported Template"}]' }
        $null = Import-Baseline @{ value = 'victim.com' }
        $script:Saved.GUID | Should -Be 'b1'
        $script:Saved.assignedTenants.value | Should -Be 'Exported Template'
    }

    It 'keeps the file''s tenants for a caller with the permission' {
        $script:CallerPermissions = @('CIPP.TemplateLibrary.ReadWrite', 'Tenant.Baselines.ReadWrite')
        $null = Import-Baseline @{ value = 'victim.com' }
        $script:Saved.assignedTenants.value | Should -Be 'victim.com'
    }
}

Describe 'Import-CIPPBaselineTemplate referenced template path' {
    BeforeAll {
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubFileContents.ps1')
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/GitHub/Get-GitHubFileTree.ps1')
        . (Join-Path $RepoRoot 'Modules/CippExtensions/Private/GitHub/ConvertTo-GitHubUriPath.ps1')
        . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GitHub/Test-CIPPRepoSource.ps1')
        function Invoke-GitHubApiRequest { param($Path, $Method) }
        function Import-CommunityTemplate { param($Template, $SHA, $Source, $Path, [switch]$Force, [switch]$ManualImport) }
    }
    BeforeEach {
        $script:Existing = $null
        $script:CallerPermissions = $null
        Mock Import-CommunityTemplate { }
        Mock Invoke-GitHubApiRequest { [pscustomobject]@{ tree = @([pscustomobject]@{ path = 'CATemplate/Block_legacy.json' }) } } -ParameterFilter { $Path -like 'repos/owner/repo/git/trees/*' }
        Mock Invoke-GitHubApiRequest { [pscustomobject]@{ sha = 's'; encoding = 'base64'; content = 'e30=' } } -ParameterFilter { $Path -like 'repos/owner/repo/contents/*' }
        Mock Invoke-GitHubApiRequest { throw "unexpected request $Path" }
    }

    It 'finds a referenced template by name when its stored path has a .. segment' {
        $Baseline = [pscustomobject]@{ templateName = 'Hardening'; assignedTenants = @(); stages = @(); referencedTemplates = @([pscustomobject]@{ path = '../../other/repo/contents/a.json'; partition = 'CATemplate'; displayName = 'Block legacy' }) }
        $null = Import-CIPPBaselineTemplate -Baseline $Baseline -FullName 'owner/repo' -Branch 'main' -SHA 'new' -Path 'b.json'
        Should -Invoke Import-CommunityTemplate -Times 1 -Exactly -ParameterFilter { $Path -eq 'CATemplate/Block_legacy.json' }
        Should -Invoke Invoke-GitHubApiRequest -Times 1 -Exactly -ParameterFilter { $Path -eq 'repos/owner/repo/contents/CATemplate/Block_legacy.json?ref=main' }
        Should -Invoke Invoke-GitHubApiRequest -Times 2 -Exactly
    }
}
