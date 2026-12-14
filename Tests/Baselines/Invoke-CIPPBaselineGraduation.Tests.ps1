BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Baselines/Invoke-CIPPBaselineGraduation.ps1')

    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPBaselineDefinition { @() }
    function Get-TenantGroups { param([switch]$SkipCache) }
    function Get-CIPPBaseline { param($ID) }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Add-CIPPBaselineHistoryEvent { param($TenantFilter, $Standard, $Mode, $TriggeredBy, $Outcome, $Detail) }
    function Write-LogMessage { param($API, $tenant, $message, $Sev) }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }
    function Expand-CIPPBaselineTemplatePackage { param($Definition, $Config) }

    $script:Baseline = [pscustomobject]@{
        GUID         = 'b1'
        templateName = 'Rollout'
        stages       = @(
            [pscustomobject]@{ name = 'Pilot'; conditions = @() }
            [pscustomobject]@{ name = 'Intune'; logic = 'and'; conditions = @([pscustomobject]@{ type = 'group'; group = [pscustomobject]@{ value = 'g1' } }) }
        )
        tenantStates = @(
            [pscustomobject]@{ tenantFilter = 'in.onmicrosoft.com'; currentStage = 1; totalStages = 2; stageName = 'Pilot'; enteredStageAt = 1 }
            [pscustomobject]@{ tenantFilter = 'out.onmicrosoft.com'; currentStage = 1; totalStages = 2; stageName = 'Pilot'; enteredStageAt = 1 }
        )
    }
}

Describe 'Invoke-CIPPBaselineGraduation' {
    BeforeEach {
        Mock Get-CIPPBaseline { $script:Baseline }
        Mock Get-TenantGroups { [pscustomobject]@{ Id = 'g1'; Name = 'Intune'; Members = @([pscustomobject]@{ defaultDomainName = 'in.onmicrosoft.com' }) } }
        Mock Add-CIPPAzDataTableEntity {}
        Mock Add-CIPPBaselineHistoryEvent {}
    }

    It 'advances only group members and reports the unmet condition for the rest' {
        $Results = @(Invoke-CIPPBaselineGraduation)
        $Results.Count | Should -Be 2
        ($Results | Where-Object TenantFilter -EQ 'in.onmicrosoft.com').Advanced | Should -BeTrue
        $Out = $Results | Where-Object TenantFilter -EQ 'out.onmicrosoft.com'
        $Out.Advanced | Should -BeFalse
        $Out.Unmet | Should -Be @('group')
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -ParameterFilter { $Entity.RowKey -eq 'in.onmicrosoft.com' -and $Entity.currentStage -eq 2 }
    }

    It 'scopes to one tenant and records who triggered it' {
        $Results = @(Invoke-CIPPBaselineGraduation -TenantFilter 'in.onmicrosoft.com' -TemplateId 'b1' -TriggeredBy 'admin@contoso.com')
        $Results.Count | Should -Be 1
        $Results[0].Stage | Should -Be 2
        $Results[0].StageName | Should -Be 'Intune'
        Should -Invoke Get-CIPPBaseline -Times 1 -ParameterFilter { $ID -eq 'b1' }
        Should -Invoke Add-CIPPBaselineHistoryEvent -Times 1 -ParameterFilter { $TriggeredBy -eq 'admin@contoso.com' }
    }

    It 'advances a tenant that misses the main conditions but meets a condition group' {
        $script:Baseline.stages[1] | Add-Member -NotePropertyName conditionGroups -NotePropertyValue @(
            [pscustomobject]@{ logic = 'and'; conditions = @([pscustomobject]@{ type = 'time'; days = 1; unit = 'days' }) }
        ) -Force
        $Results = @(Invoke-CIPPBaselineGraduation)
        ($Results | Where-Object TenantFilter -EQ 'out.onmicrosoft.com').Advanced | Should -BeTrue
        ($Results | Where-Object TenantFilter -EQ 'in.onmicrosoft.com').Advanced | Should -BeTrue
    }

    It 'holds a tenant that meets no condition group and reports every unmet condition' {
        $script:Baseline.stages[1] | Add-Member -NotePropertyName conditionGroups -NotePropertyValue @(
            [pscustomobject]@{ logic = 'and'; conditions = @([pscustomobject]@{ type = 'manual' }) }
        ) -Force
        $Out = @(Invoke-CIPPBaselineGraduation) | Where-Object TenantFilter -EQ 'out.onmicrosoft.com'
        $Out.Advanced | Should -BeFalse
        $Out.Unmet | Should -Be @('group', 'manual')
        $script:Baseline.stages[1].PSObject.Properties.Remove('conditionGroups')
    }

    Context 'tenant without a stored state' {
        BeforeEach {
            $script:Baseline = [pscustomobject]@{
                GUID         = 'b4'
                templateName = 'Rollout'
                stages       = @(
                    [pscustomobject]@{ name = 'Report'; conditions = @() }
                    [pscustomobject]@{ name = 'Remediate'; logic = 'and'; conditions = @([pscustomobject]@{ type = 'time'; days = 7; unit = 'days' }) }
                )
                tenantStates = @(
                    [pscustomobject]@{ tenantFilter = 'new.onmicrosoft.com'; customerId = 'cid-new'; currentStage = 1; totalStages = 2; stageName = 'Report'; enteredStageAt = $null }
                    [pscustomobject]@{ tenantFilter = 'old.onmicrosoft.com'; customerId = 'cid-old'; currentStage = 1; totalStages = 2; stageName = 'Report'; enteredStageAt = 1 }
                )
            }
            Mock Get-CIPPBaseline { $script:Baseline }
        }

        It 'stores a stage 1 state entered now and holds the time condition' {
            $Results = @(Invoke-CIPPBaselineGraduation)
            $New = $Results | Where-Object TenantFilter -EQ 'new.onmicrosoft.com'
            $New.Advanced | Should -BeFalse
            $New.Unmet | Should -Be @('time')
            ($Results | Where-Object TenantFilter -EQ 'old.onmicrosoft.com').Advanced | Should -BeTrue
            Should -Invoke Add-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
                @($Entity).Count -eq 1 -and $Entity[0].RowKey -eq 'cid-new' -and $Entity[0].currentStage -eq 1 -and $Entity[0].enteredStageAt -gt 1
            }
        }

        It 'leaves tenants outside a scoped evaluation without a state' {
            $null = @(Invoke-CIPPBaselineGraduation -TenantFilter 'old.onmicrosoft.com')
            Should -Invoke Add-CIPPAzDataTableEntity -Times 0 -Exactly -ParameterFilter { @($Entity)[0].RowKey -eq 'cid-new' }
        }
    }

    Context 'variable condition' {
        BeforeEach {
            function Get-CIPPTextReplacement { param($TenantFilter, $Text) }
            $script:Baseline = [pscustomobject]@{
                GUID         = 'b3'
                templateName = 'Rollout'
                stages       = @(
                    [pscustomobject]@{ name = 'Reporting'; conditions = @() }
                    [pscustomobject]@{ name = 'Remediate'; logic = 'and'; conditions = @([pscustomobject]@{ type = 'variable'; variable = '%REMEDIATE_MODE%'; operator = 'eq'; value = '1' }) }
                )
                tenantStates = @([pscustomobject]@{ tenantFilter = 't.onmicrosoft.com'; currentStage = 1; totalStages = 2; stageName = 'Reporting'; enteredStageAt = 1 })
            }
            Mock Get-CIPPBaseline { $script:Baseline }
            # Behaves like the real helper: only the exact %NAME% token resolves, anything else comes back verbatim.
            Mock Get-CIPPTextReplacement { if ($Text -eq '%REMEDIATE_MODE%') { '1' } else { $Text } }
        }

        It 'resolves a variable picked from the list, which is stored as a %NAME% token' {
            $Result = @(Invoke-CIPPBaselineGraduation -TemplateId 'b3')[0]
            $Result.Advanced | Should -BeTrue
            Should -Invoke Get-CIPPTextReplacement -Times 1 -ParameterFilter { $Text -eq '%REMEDIATE_MODE%' -and $TenantFilter -eq 't.onmicrosoft.com' }
        }

        It 'resolves a hand-typed bare variable name the same way' {
            $script:Baseline.stages[1].conditions[0].variable = 'REMEDIATE_MODE'
            $Result = @(Invoke-CIPPBaselineGraduation -TemplateId 'b3')[0]
            $Result.Advanced | Should -BeTrue
        }

        It 'holds the stage when the variable value does not match' {
            $script:Baseline.stages[1].conditions[0].value = '0'
            $Result = @(Invoke-CIPPBaselineGraduation -TemplateId 'b3')[0]
            $Result.Advanced | Should -BeFalse
            $Result.Unmet | Should -Be @('variable')
        }
    }

    Context 'success condition' {
        BeforeEach {
            $script:Baseline = [pscustomobject]@{
                GUID         = 'b2'
                templateName = 'Rollout'
                stages       = @(
                    [pscustomobject]@{ name = 'Pilot'; conditions = @(); standardsConfig = @([pscustomobject]@{ instance = 'standards.A' }, [pscustomobject]@{ instance = 'standards.B' }) }
                    [pscustomobject]@{ name = 'Next'; logic = 'and'; conditions = @([pscustomobject]@{ type = 'success' }) }
                )
                tenantStates = @([pscustomobject]@{ tenantFilter = 't.onmicrosoft.com'; currentStage = 1; totalStages = 2; stageName = 'Pilot'; enteredStageAt = 1 })
            }
            Mock Get-CIPPBaseline { $script:Baseline }
        }

        It 'treats a standard the tenant cannot license as aligned instead of blocking the stage' {
            Mock Get-CIPPAzDataTableEntity {
                @(
                    [pscustomobject]@{ StandardName = 'standards.A'; Status = 'Compliant' }
                    [pscustomobject]@{ StandardName = 'standards.B'; Status = 'Skipped - No License' }
                )
            }
            $Result = @(Invoke-CIPPBaselineGraduation -TemplateId 'b2')[0]
            $Result.Advanced | Should -BeTrue
            $Result.Stage | Should -Be 2
        }

        It 'still holds the stage while a licensable standard drifts' {
            Mock Get-CIPPAzDataTableEntity {
                @(
                    [pscustomobject]@{ StandardName = 'standards.A'; Status = 'Drift' }
                    [pscustomobject]@{ StandardName = 'standards.B'; Status = 'Skipped - No License' }
                )
            }
            $Result = @(Invoke-CIPPBaselineGraduation -TemplateId 'b2')[0]
            $Result.Advanced | Should -BeFalse
            $Result.Unmet | Should -Be @('success')
        }
    }
}
