# The request carries the caller's sign-in headers and the environment holds the instance's own credentials, so an entrypoint picks the fields it returns.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $EntrypointRoot = Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions'

    $script:Parsed = @(foreach ($File in Get-ChildItem -Path $EntrypointRoot -Filter 'Invoke-*.ps1' -Recurse -File) {
            [pscustomobject]@{
                Name = $File.Name
                Ast  = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)
            }
        })

    $script:IsWholeRequest = {
        param($Node)
        if ($Node -is [System.Management.Automation.Language.PipelineAst] -and $Node.PipelineElements.Count -eq 1) { $Node = $Node.PipelineElements[0] }
        if ($Node -is [System.Management.Automation.Language.CommandExpressionAst]) { $Node = $Node.Expression }
        $Node -is [System.Management.Automation.Language.VariableExpressionAst] -and $Node.VariablePath.UserPath -in 'Request', 'TriggerMetadata'
    }
}

Describe 'HTTP entrypoint response contents' {
    It 'has entrypoints to inspect' {
        $script:Parsed.Count | Should -BeGreaterThan 100
    }

    It 'never copies the whole request or trigger metadata into a value' {
        $Offenders = @(foreach ($Entry in $script:Parsed) {
                foreach ($Node in $Entry.Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -or $args[0] -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
                    $Values = if ($Node -is [System.Management.Automation.Language.HashtableAst]) { $Node.KeyValuePairs.ForEach({ $_.Item2 }) } else { $Node.Right }
                    foreach ($Value in $Values) {
                        if (& $script:IsWholeRequest $Value) { "$($Entry.Name):$($Value.Extent.StartLineNumber)  $($Value.Parent.Extent.Text)" }
                    }
                }
            })
        $Offenders | Should -BeNullOrEmpty -Because 'an entrypoint returns the request fields it names, never the whole request'
    }

    It 'reads the environment for single variables or for names, never for every value' {
        $Offenders = @(foreach ($Entry in $script:Parsed) {
                foreach ($Node in $Entry.Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -or $args[0] -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
                    $ListsEnvironment = if ($Node -is [System.Management.Automation.Language.CommandAst]) {
                        $Node.CommandElements.Where({ $_.Extent.Text -match '^[''"]?env:\\?\*?[''"]?$' }, 'First').Count -gt 0
                    } else {
                        "$($Node.Member.Extent.Text)" -eq 'GetEnvironmentVariables' -and "$($Node.Parent.Member.Extent.Text)" -ne 'Keys'
                    }
                    if ($ListsEnvironment) { "$($Entry.Name):$($Node.Extent.StartLineNumber)  $($Node.Extent.Text)" }
                }
            })
        $Offenders | Should -BeNullOrEmpty -Because 'environment values include the instance''s own credentials'
    }
}
