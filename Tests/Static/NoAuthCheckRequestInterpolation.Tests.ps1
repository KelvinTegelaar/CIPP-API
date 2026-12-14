# -NoAuthCheck sends a Graph or Partner Center request without the tenant and path check, so a request value may only
# be written into its URL as a [guid].

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:ModulesRoot = Join-Path $BackendRoot 'Modules'
    $script:Helpers = 'New-GraphGetRequest', 'New-GraphPOSTRequest'
}

Describe 'Graph calls with -NoAuthCheck' {
    It 'write a request value into the URL only as a [guid]' {
        $Checked = 0
        $Offenders = foreach ($File in Get-ChildItem -Path $script:ModulesRoot -Include '*.ps1' -File -Recurse | Select-String -Pattern 'NoAuthCheck' -List) {
            $Ast = [System.Management.Automation.Language.Parser]::ParseFile($File.Path, [ref]$null, [ref]$null)
            foreach ($Call in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -in $script:Helpers }, $true)) {
                $Elements = $Call.CommandElements
                $Unchecked = $false
                $Uri = $null
                for ($i = 1; $i -lt $Elements.Count; $i++) {
                    if ($Elements[$i] -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
                    if ($Elements[$i].ParameterName -eq 'NoAuthCheck') { $Unchecked = $true }
                    if ($Elements[$i].ParameterName -eq 'uri') { $Uri = $Elements[$i].Argument ?? $Elements[$i + 1] }
                }
                if (-not $Unchecked -or $null -eq $Uri) { continue }
                $Checked++
                foreach ($Value in $Uri.FindAll({ $args[0] -is [System.Management.Automation.Language.VariableExpressionAst] -and $args[0].VariablePath.UserPath -eq 'Request' }, $true)) {
                    $IsGuid = $false
                    for ($Node = $Value.Parent; $Node -and $Node -ne $Call; $Node = $Node.Parent) {
                        if ($Node -is [System.Management.Automation.Language.ConvertExpressionAst] -and $Node.StaticType -eq [guid]) { $IsGuid = $true; break }
                    }
                    if (-not $IsGuid) { "$($File.Filename):$($Call.Extent.StartLineNumber) $($Call.GetCommandName())" }
                }
            }
        }
        $Checked | Should -BeGreaterThan 150
        $Offenders | Should -BeNullOrEmpty
    }
}
