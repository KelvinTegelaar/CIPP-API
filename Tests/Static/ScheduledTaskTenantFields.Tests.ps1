# Push-ExecScheduledCommand sets the tenant fields it knows by name, in a task's stored parameters, to the task's own
# tenant. This test finds every tenant-like field a function reads from its -Item and fails on one that is neither in
# that list nor recorded below. An entry below says what the field holds and that the scheduler does not set it; it
# does not say the field needs no check.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:ModulesRoot = Join-Path $BackendRoot 'Modules'
    $ExecutorPath = Get-ChildItem -Path $script:ModulesRoot -Recurse -Filter 'Push-ExecScheduledCommand.ps1' -File | Select-Object -First 1 -ExpandProperty FullName
    $Executor = [System.Management.Automation.Language.Parser]::ParseFile($ExecutorPath, [ref]$null, [ref]$null)

    $script:Lists = @{}
    foreach ($Check in $Executor.FindAll({ $args[0] -is [System.Management.Automation.Language.BinaryExpressionAst] -and $args[0].Operator -eq 'Inotin' }, $true)) {
        $script:Lists[$Check.Left.Extent.Text] = @($Check.Right.FindAll({ $args[0] -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true).Value)
    }
    $script:TenantFields = $script:Lists['$Key']
    $script:Modules = $script:Lists['$Command.ModuleName']

    $script:NotSetByName = @{
        customer                    = 'A GDAP relationship object. Its tenantId is set; its other fields are not.'
        Tenants                     = 'A list of per-tenant entries. TenantFilter and TenantId are set in each; other fields are not.'
        TenantParams                = 'Parameters passed to Get-Tenants. TenantFilter is set; its other parameters are not.'
        TenantIdentifiers           = 'Strings removed from a snapshot before it is stored. Not set.'
        partnerTenantId             = 'The partner tenant an onboarding runs under. Not set.'
        ReverseTenantLookup         = 'A switch. Not set.'
        ReverseTenantLookupProperty = 'The name of a result property. Not set.'
        StandardsExcludeAllTenants  = 'A switch. Not set.'
    }
}

Describe 'Tenant fields a scheduled task can pass to a function' {
    It 'are set to the task tenant by Push-ExecScheduledCommand or are recorded here as not set' {
        $script:TenantFields | Should -Contain 'TenantFilter'
        $script:Modules | Should -Contain 'CIPPActivityTriggers'

        $Unlisted = foreach ($Module in $script:Modules) {
            foreach ($File in Get-ChildItem -Path (Join-Path $script:ModulesRoot $Module) -Filter '*.ps1' -File -Recurse) {
                $Ast = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)
                foreach ($Function in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
                    $Parameters = $Function.Body.ParamBlock ? $Function.Body.ParamBlock.Parameters : $Function.Parameters
                    if (@($Parameters.Name.VariablePath.UserPath) -notcontains 'Item') { continue }
                    foreach ($Read in $Function.Body.FindAll({ $args[0] -is [System.Management.Automation.Language.MemberExpressionAst] -and $args[0].Expression.Extent.Text -eq '$Item' -and $args[0].Member -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)) {
                        $Field = $Read.Member.Value
                        if ($Field -notmatch 'tenant|customer|domainname' -or $Field -in $script:TenantFields -or $script:NotSetByName.ContainsKey($Field)) { continue }
                        "$($File.Name):$($Read.Extent.StartLineNumber) `$Item.$Field"
                    }
                }
            }
        }
        $Unlisted | Should -BeNullOrEmpty
    }
}
