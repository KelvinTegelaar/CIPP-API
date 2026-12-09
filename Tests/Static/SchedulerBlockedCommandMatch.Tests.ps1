# The scheduler block list and the privileged-user check both hold function names. A stored command can name the same
# function in other ways ('Module\Function', for one), so a check against either compares the name of the command that
# was resolved ($Command.Name), never the stored or requested text.

BeforeAll {
    $ModulesRoot = Join-Path (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))) 'Modules'
    $MembershipOperators = @{ Iin = 'Left'; Inotin = 'Left'; Icontains = 'Right'; Inotcontains = 'Right' }

    $script:Checks = [System.Collections.Generic.List[object]]::new()
    $script:TargetCalls = [System.Collections.Generic.List[object]]::new()
    foreach ($File in Get-ChildItem -Path $ModulesRoot -Filter '*.ps1' -Recurse -File) {
        $UsesList = $File.Name -ne 'Get-CIPPSchedulerBlockedCommands.ps1' -and (Select-String -LiteralPath $File.FullName -Pattern 'Get-CIPPSchedulerBlockedCommands' -SimpleMatch -Quiet)
        $UsesTarget = $File.Name -ne 'Get-CIPPPrivilegedUserTaskTarget.ps1' -and (Select-String -LiteralPath $File.FullName -Pattern 'Get-CIPPPrivilegedUserTaskTarget' -SimpleMatch -Quiet)
        if (-not $UsesList -and -not $UsesTarget) { continue }
        $Ast = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)
        foreach ($Call in $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            $Name = $Call.GetCommandName()
            if ($Name -eq 'Get-CIPPSchedulerBlockedCommands') {
                $Comparison = $Call.Parent
                while ($Comparison -and $Comparison -isnot [System.Management.Automation.Language.BinaryExpressionAst] -and $Comparison -isnot [System.Management.Automation.Language.StatementBlockAst]) {
                    $Comparison = $Comparison.Parent
                }
                if ($Comparison -isnot [System.Management.Automation.Language.BinaryExpressionAst]) { continue }
                $Side = $MembershipOperators["$($Comparison.Operator)"]
                if (-not $Side) { continue }
                $script:Checks.Add([pscustomobject]@{
                        Where    = ('{0}:{1}' -f $File.Name, $Call.Extent.StartLineNumber)
                        Compared = $Comparison.$Side
                    })
            } elseif ($Name -eq 'Get-CIPPPrivilegedUserTaskTarget') {
                $Elements = $Call.CommandElements
                for ($i = 1; $i -lt $Elements.Count - 1; $i++) {
                    if ($Elements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $Elements[$i].ParameterName -eq 'Command') {
                        $script:TargetCalls.Add([pscustomobject]@{
                                Where    = ('{0}:{1}' -f $File.Name, $Call.Extent.StartLineNumber)
                                Compared = $Elements[$i + 1]
                            })
                    }
                }
            }
        }
    }

    function Test-ResolvedName {
        param($Node)
        $Node -is [System.Management.Automation.Language.MemberExpressionAst] -and $Node.Member.Extent.Text -eq 'Name'
    }
}

Describe 'Scheduler command name checks' {
    It 'finds the creation, dispatch and execution checks' {
        $script:Checks.Count | Should -BeGreaterOrEqual 3
    }

    It 'compares the resolved command name with the block list in every membership check' {
        $Offenders = foreach ($Check in $script:Checks) {
            if (-not (Test-ResolvedName $Check.Compared)) { '{0}  {1}' -f $Check.Where, $Check.Compared.Extent.Text }
        }
        $Offenders | Should -BeNullOrEmpty
    }

    It 'passes a resolved command name or a fixed name to the privileged-user check' {
        $Offenders = foreach ($Call in $script:TargetCalls) {
            $IsFixedName = $Call.Compared -is [System.Management.Automation.Language.StringConstantExpressionAst]
            if (-not $IsFixedName -and -not (Test-ResolvedName $Call.Compared)) { '{0}  {1}' -f $Call.Where, $Call.Compared.Extent.Text }
        }
        $script:TargetCalls.Count | Should -BeGreaterOrEqual 3
        $Offenders | Should -BeNullOrEmpty
    }
}
