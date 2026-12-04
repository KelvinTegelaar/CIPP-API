# The Extensionsconfig row is stored split (SplitOverProps, config_Part0..N) once it outgrows one table property.
# Get-AzDataTableEntity returns the parts as stored, so a raw read sees no config property and every extension looks
# unconfigured; Get-CIPPAzDataTableEntity reassembles the row.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:ModulesRoot = Join-Path $BackendRoot 'Modules'
    $script:Vendored = 'MicrosoftTeams|AzBobbyTables|DNSHealth|HuduAPI'
    # Known raw reads not fixed yet. Remove an entry once its file reads through Get-CIPPAzDataTableEntity.
    $script:Known = @('Invoke-CIPPGraphWebhookProcessing.ps1')
}

Describe 'Extensionsconfig reads' {
    It 'go through Get-CIPPAzDataTableEntity so a split row is reassembled' {
        $TableVariables = 0
        $Offenders = foreach ($File in Get-ChildItem -Path $script:ModulesRoot -Include '*.ps1', '*.psm1' -File -Recurse) {
            if ($File.FullName -match "[\\/]($script:Vendored)[\\/]") { continue }
            $Ast = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)

            # Every assignment in the file, by variable, so each read is matched to the table its variable held at that point.
            $Assignments = @($Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                        $args[0].Left -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))
            foreach ($Assignment in $Assignments) {
                $Assignment | Add-Member -NotePropertyName IsExtensionsConfig -NotePropertyValue ([bool]$Assignment.Right.Find({
                            $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Get-CIPPTable' -and
                            @($args[0].CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $_.Value -eq 'Extensionsconfig' }).Count -gt 0
                        }, $true)) -Force
                if ($Assignment.IsExtensionsConfig) { $TableVariables++ }
            }

            foreach ($Call in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Get-AzDataTableEntity' }, $true)) {
                foreach ($Splat in @($Call.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Splatted })) {
                    $Latest = $Assignments |
                        Where-Object { $_.Left.VariablePath.UserPath -eq $Splat.VariablePath.UserPath -and $_.Extent.StartOffset -lt $Call.Extent.StartOffset } |
                        Sort-Object { $_.Extent.StartOffset } | Select-Object -Last 1
                    if ($Latest.IsExtensionsConfig) { [pscustomobject]@{ File = $File.Name; Line = $Call.Extent.StartLineNumber } }
                }
            }
        }

        $TableVariables | Should -BeGreaterThan 40
        @($Offenders | Where-Object File -NotIn $script:Known | ForEach-Object { "$($_.File):$($_.Line)" }) | Should -BeNullOrEmpty
        # A fixed file left in Known would let a new raw read in that file through unnoticed.
        @($script:Known | Where-Object { $_ -notin $Offenders.File }) | Should -BeNullOrEmpty
    }
}
