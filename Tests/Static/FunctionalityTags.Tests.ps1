# The scheduler form's command list and the check on saving a scheduled task read .FUNCTIONALITY through
# PowerShell's help parser. A help block the parser drops, or a tag it reads with other text, is not the tag written.

Describe 'Functionality tags' {
    It 'reads every .FUNCTIONALITY tag as it is written' {
        $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
        $ModulesRoot = Join-Path $BackendRoot 'Modules'
        $Written = [regex]'(?im)^[ \t#]*\.FUNCTIONALITY(?:[ \t]*\r?\n[ \t#]*)*[ \t]*(\S.*?)[ \t]*\r?$'
        $Tagged = 0
        $Offenders = foreach ($File in Get-ChildItem -Path $ModulesRoot -Filter '*.ps1' -File -Recurse) {
            $Text = [System.IO.File]::ReadAllText($File.FullName)
            $WrittenTags = $Written.Matches($Text).ForEach({ $_.Groups[1].Value })
            if (-not $WrittenTags) { continue }
            $Tagged++
            $ReadTags = foreach ($Definition in [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null).FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
                $Own = [System.Management.Automation.Language.Parser]::ParseInput($Definition.Extent.Text, [ref]$null, [ref]$null).EndBlock.Statements[0]
                $Tag = ([string]$Own.GetHelpContent().Functionality).Trim() -replace '\s+', ' '
                if ($Tag) { $Tag }
            }
            if (($WrittenTags -join ' | ') -cne ($ReadTags -join ' | ')) {
                "$($File.FullName.Substring($ModulesRoot.Length + 1)): written '$($WrittenTags -join "', '")', read '$($ReadTags -join "', '")'"
            }
        }
        $Tagged | Should -BeGreaterThan 2000
        $Offenders | Should -BeNullOrEmpty -Because 'a line that starts with a dot and a word inside the help block, or a comment directly under it, changes what the parser returns'
    }
}
