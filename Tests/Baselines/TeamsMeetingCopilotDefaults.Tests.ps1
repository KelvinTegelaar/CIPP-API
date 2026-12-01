BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:Definition = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/Teams Standards/TeamsMeetingCopilotDefaults.json') -Raw | ConvertFrom-Json
    $script:Global = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/Teams Standards/TeamsGlobalMeetingPolicy.json') -Raw | ConvertFrom-Json

    $Ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Invoke-CIPPBaselineStandard.ps1'), [ref]$null, [ref]$null)
    $Assign = $Ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$Render' }, $true)
    $script:Render = [scriptblock]::Create($Assign.Right.Expression.Extent.Text.Trim('{', '}'))
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function New-TeamsRequestV2 { param($TenantFilter, $Type, $Action, $Identity, $Parameters, [switch]$NoRead) }
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Expand-CIPPBaselineToken.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineTeamsRequest.ps1')
    function Invoke-Render { param($Template, $Variables) $Definition = $script:Definition; & $script:Render $Template $Variables }
}

Describe 'TeamsMeetingCopilotDefaults definition' {
    It 'is a separate standard from the CIS-tagged Global meeting policy' {
        $script:Definition.tag | Should -BeNullOrEmpty
        $script:Definition.PSObject.Properties.Name | Should -Not -Contain 'appliesToTest'
        $script:Global.variables.PSObject.Properties.Name | Should -Not -Contain 'Copilot'
        $script:Global.variables.PSObject.Properties.Name | Should -Not -Contain 'AutoRecording'
    }

    It 'declares both variables omitWhenBlank with a blank default and a keep-current option' {
        foreach ($Name in 'Copilot', 'AutoRecording') {
            $Variable = $script:Definition.variables.$Name
            $Variable.omitWhenBlank | Should -BeTrue
            $Variable.default | Should -Be ''
            $Variable.options[0].value | Should -Be ''
            $script:Definition.expected.$Name | Should -Be "%$Name%"
            $script:Definition.remediate.cmdlets[0].params.$Name | Should -Be "%$Name%"
        }
    }

    It 'offers exactly the documented Copilot and AutoRecording values' {
        @($script:Definition.variables.Copilot.options.value | Where-Object { $_ }) | Should -Be @('Enabled', 'EnabledWithTranscript', 'EnabledWithTranscriptDefaultOn', 'Disabled')
        @($script:Definition.variables.AutoRecording.options.value | Where-Object { $_ }) | Should -Be @('Enabled', 'Disabled')
    }

    It 'never writes AllowTranscription or the unreleased AutomaticallyStartCopilot' {
        $script:Definition.variables.PSObject.Properties.Name | Should -Be @('Copilot', 'AutoRecording')
        $script:Definition.remediate.cmdlets[0].params.PSObject.Properties.Name | Should -Be @('Copilot', 'AutoRecording')
    }

    It 'reads the cached meeting policy and writes it through the Teams executor' {
        $script:Definition.read.cacheType | Should -Be 'CsTeamsMeetingPolicy'
        $script:Definition.remediate.executor | Should -Be 'TeamsRequest'
        $script:Definition.remediate.cmdlets[0].cmdlet | Should -Be 'Set-CsTeamsMeetingPolicy'
        $script:Definition.remediate.cmdlets[0].PSObject.Properties.Name | Should -Not -Contain 'identity'
    }
}

Describe 'TeamsMeetingCopilotDefaults rendering and write' {
    BeforeEach { Mock New-TeamsRequestV2 { } }

    It 'omits both settings from expected and params when both are blank' {
        $Variables = [PSCustomObject]@{ Copilot = ''; AutoRecording = '' }
        @((Invoke-Render $script:Definition.expected $Variables).PSObject.Properties).Count | Should -Be 0
        @((Invoke-Render $script:Definition.remediate.cmdlets[0].params $Variables).PSObject.Properties).Count | Should -Be 0
    }

    It 'sets Copilot alone and leaves AutoRecording out' {
        $Variables = [PSCustomObject]@{ Copilot = 'EnabledWithTranscriptDefaultOn'; AutoRecording = '' }
        $Expected = Invoke-Render $script:Definition.expected $Variables
        $Expected.PSObject.Properties.Name | Should -Be @('Copilot')
        $Expected.Copilot | Should -Be 'EnabledWithTranscriptDefaultOn'
        $Remediate = Invoke-Render $script:Definition.remediate $Variables
        Invoke-CIPPBaselineTeamsRequest -Remediate $Remediate -TenantFilter 'contoso.onmicrosoft.com' -Current $null
        Should -Invoke New-TeamsRequestV2 -Times 1 -Exactly -ParameterFilter {
            $Type -eq 'Set-CsTeamsMeetingPolicy' -and $Action -eq 'Set' -and $Identity -eq 'Global' -and
            @($Parameters.Keys).Count -eq 1 -and $Parameters['Copilot'] -eq 'EnabledWithTranscriptDefaultOn'
        }
    }

    It 'sets AutoRecording alone and leaves Copilot out' {
        $Variables = [PSCustomObject]@{ Copilot = ''; AutoRecording = 'Enabled' }
        $Remediate = Invoke-Render $script:Definition.remediate $Variables
        Invoke-CIPPBaselineTeamsRequest -Remediate $Remediate -TenantFilter 'contoso.onmicrosoft.com' -Current $null
        Should -Invoke New-TeamsRequestV2 -Times 1 -Exactly -ParameterFilter {
            $Identity -eq 'Global' -and @($Parameters.Keys).Count -eq 1 -and $Parameters['AutoRecording'] -eq 'Enabled'
        }
    }

    It 'sets both in one Set-CsTeamsMeetingPolicy call' {
        $Variables = [PSCustomObject]@{ Copilot = 'Disabled'; AutoRecording = 'Disabled' }
        $Remediate = Invoke-Render $script:Definition.remediate $Variables
        Invoke-CIPPBaselineTeamsRequest -Remediate $Remediate -TenantFilter 'contoso.onmicrosoft.com' -Current $null
        Should -Invoke New-TeamsRequestV2 -Times 1 -Exactly -ParameterFilter {
            @($Parameters.Keys).Count -eq 2 -and $Parameters['Copilot'] -eq 'Disabled' -and $Parameters['AutoRecording'] -eq 'Disabled'
        }
    }

    It 'unwraps the option objects the picker saves' {
        $Variables = [PSCustomObject]@{
            Copilot       = [PSCustomObject]@{ label = 'On'; value = 'Enabled' }
            AutoRecording = [PSCustomObject]@{ label = 'Off'; value = 'Disabled' }
        }
        $Rendered = Invoke-Render $script:Definition.remediate.cmdlets[0].params $Variables
        $Rendered.Copilot | Should -Be 'Enabled'
        $Rendered.AutoRecording | Should -Be 'Disabled'
    }
}
