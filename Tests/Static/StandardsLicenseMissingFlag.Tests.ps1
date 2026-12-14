# A compare row that reports a missing licence must carry -LicenseAvailable $false. Without it the row
# is classified Non-Compliant and drift emails it as a new deviation on every run. Rows whose value
# starts with 'License Missing:' are recognised by their text and may omit the flag.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:Files = @(foreach ($Module in 'CIPPStandards', 'CIPPCore', 'CIPPActivityTriggers') {
            Get-ChildItem -Path (Join-Path $BackendRoot "Modules/$Module") -Filter '*.ps1' -File -Recurse
        })
    if ($script:Files.Count -lt 200) { throw "Expected the module sources to be present; found $($script:Files.Count) files" }
}

Describe 'Standards licence-missing compare rows' {
    It 'flag LicenseAvailable false whenever the reported value is about a missing licence' {
        $Offenders = foreach ($File in $script:Files) {
            $Ast = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)
            $Calls = $Ast.FindAll({
                    param($Node)
                    $Node -is [System.Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -eq 'Set-CIPPStandardsCompareField'
                }, $true)
            foreach ($Call in $Calls) {
                $Values = @{}
                $Elements = $Call.CommandElements
                for ($i = 1; $i -lt $Elements.Count; $i++) {
                    if ($Elements[$i] -is [System.Management.Automation.Language.CommandParameterAst]) {
                        $Argument = $Elements[$i].Argument
                        if (-not $Argument -and ($i + 1) -lt $Elements.Count -and $Elements[$i + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) {
                            $Argument = $Elements[$i + 1]
                        }
                        $Values[$Elements[$i].ParameterName] = if ($Argument) { $Argument.Extent.Text } else { '' }
                    }
                }
                $Reported = "$($Values['FieldValue']) $($Values['CurrentValue'])"
                if ($Reported -notmatch 'licen[cs]e') { continue }
                if ($Values['FieldValue'] -match '^["'']License Missing:') { continue }
                if ($Values['LicenseAvailable'] -eq '$false') { continue }
                '{0}:{1}' -f $File.Name, $Call.Extent.StartLineNumber
            }
        }
        @($Offenders) | Should -BeNullOrEmpty -Because 'a licence-missing row without -LicenseAvailable $false is reported as drift'
    }
}
