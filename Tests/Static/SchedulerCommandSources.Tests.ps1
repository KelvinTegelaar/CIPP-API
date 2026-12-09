# The scheduler form lists the CIPPCore functions tagged neither Internal nor Entrypoint, and CIPP's own pages
# post a few commands by name. Saving a task must accept exactly those plus the alerts, except a command on the
# scheduler's blocked list.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $ModulesRoot = Join-Path $BackendRoot 'Modules'
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    # CIPPCore as a worker loads it, with the tag the form's list is built from (build-function-parameters.ps1).
    $Definitions = [System.Collections.Generic.List[string]]::new()
    $script:CoreCommands = foreach ($File in Get-ChildItem -Path (Join-Path $ModulesRoot 'CIPPCore/Public') -Filter '*.ps1' -File -Recurse) {
        foreach ($Definition in [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null).FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
            $Definitions.Add($Definition.Extent.Text)
            if ($Definition.Name -ne $File.BaseName) { continue }
            $Tag = ([string]$Definition.GetHelpContent().Functionality).Trim()
            [pscustomobject]@{ Name = $Definition.Name; Offered = $Tag -notin 'entryPoint', 'internal' -and $Tag -notmatch 'Entrypoint' }
        }
    }
    $script:CoreFixture = New-Module -Name CIPPCore -ArgumentList $Definitions, $script:CoreCommands.Name -ScriptBlock {
        param($Definitions, $Exports)
        foreach ($Definition in $Definitions) { . ([scriptblock]::Create($Definition)) }
        Export-ModuleMember -Function $Exports
    }

    $CoreNames = [System.Collections.Generic.HashSet[string]]::new([string[]]$script:CoreCommands.Name, [System.StringComparer]::OrdinalIgnoreCase)
    $script:OtherCommands = foreach ($Module in Get-ChildItem -Path $ModulesRoot -Directory) {
        if ($Module.Name -eq 'CIPPCore' -or -not (Test-Path (Join-Path $Module.FullName 'Public'))) { continue }
        foreach ($File in Get-ChildItem -Path (Join-Path $Module.FullName 'Public') -Filter '*.ps1' -File -Recurse) {
            if (-not $CoreNames.Contains($File.BaseName)) { [pscustomobject]@{ Name = $File.BaseName; Module = $Module.Name } }
        }
    }

    $script:PagePosts = foreach ($File in Get-ChildItem -Path (Join-Path (Split-Path -Parent $BackendRoot) 'frontend/src') -Include '*.jsx', '*.js' -File -Recurse) {
        $Text = [System.IO.File]::ReadAllText($File.FullName)
        if ($Text -notmatch '/api/AddScheduledItem') { continue }
        foreach ($Match in [regex]::Matches($Text, '(?i)\bcommand:\s*\{[^}]*?value:\s*[`''"]([\w-]+)[`''"]')) { $Match.Groups[1].Value }
    }

    $script:OriginalRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $BackendRoot
    # Aliases, so the real functions stay the ones the endpoint reads from the function: drive.
    function Get-FixtureTable { param($TableName) @{} }
    function Add-FixtureScheduledTask { param($Task, $Headers, $Hidden, $DisallowDuplicateName, $DesiredStartTime) 'Task saved' }
    function Write-FixtureLogMessage { param($headers, $API, $message, $Sev) }
    function Assert-FixtureTenantAccess { param($Request, $TenantFilter, $RequiredPermission) }
    Set-Alias -Name Get-CIPPTable -Value Get-FixtureTable
    Set-Alias -Name Add-CIPPScheduledTask -Value Add-FixtureScheduledTask
    Set-Alias -Name Write-LogMessage -Value Write-FixtureLogMessage
    Set-Alias -Name Assert-CippTenantAccess -Value Assert-FixtureTenantAccess
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath (Join-Path $ModulesRoot 'CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Scheduler/Invoke-AddScheduledItem.ps1') -Raw)))

    $script:Blocked = Get-CIPPSchedulerBlockedCommands
    $script:LoadedModules = (Get-Module).Name

    function Get-SaveStatus {
        param($Command)
        [int](Invoke-AddScheduledItem -Request ([pscustomobject]@{ Body = [pscustomobject]@{ Command = [pscustomobject]@{ value = $Command } }; Query = @{}; Headers = @{} })).StatusCode
    }
}

AfterAll {
    $env:CIPPRootPath = $script:OriginalRootPath
    Remove-Module -ModuleInfo $script:CoreFixture -Force
}

Describe 'Scheduler command sources' {
    It 'saves every CIPPCore command the scheduler form offers that is not blocked, and no other' {
        $script:CoreCommands.Count | Should -BeGreaterThan 900
        @($script:CoreCommands.Where({ $_.Offered })).Count | Should -BeGreaterThan 300
        @($script:CoreCommands.Where({ $_.Offered -and $_.Name -in $script:Blocked })).Count | Should -BeGreaterThan 0

        $Offenders = foreach ($Command in $script:CoreCommands) {
            $Expected = ($Command.Offered -or $Command.Name -eq 'Push-ExecGenerateReportBuilderReport') -and $Command.Name -notin $script:Blocked ? 200 : 400
            $Status = Get-SaveStatus $Command.Name
            if ($Status -ne $Expected) { "$($Command.Name): $Status, expected $Expected" }
        }
        $Offenders | Should -BeNullOrEmpty
    }

    It 'saves every alert and no other command outside CIPPCore' {
        @($script:OtherCommands.Where({ $_.Module -eq 'CIPPAlerts' })).Count | Should -BeGreaterThan 60
        $script:OtherCommands.Count | Should -BeGreaterThan 1000

        $Offenders = foreach ($Command in $script:OtherCommands) {
            $Expected = $Command.Module -eq 'CIPPAlerts' -and $Command.Name -match '^Get-CIPPAlert\w+$' -and $Command.Name -notin $script:Blocked ? 200 : 400
            $Status = Get-SaveStatus $Command.Name
            if ($Status -ne $Expected) { "$($Command.Module)\$($Command.Name): $Status, expected $Expected" }
        }
        $Offenders | Should -BeNullOrEmpty
        (Get-Module).Name.Where({ $_ -notin $script:LoadedModules }) | Should -BeNullOrEmpty
    }

    It 'saves every command a CIPP page posts by name' {
        @($script:PagePosts | Sort-Object -Unique).Count | Should -BeGreaterThan 3

        $Offenders = foreach ($Command in $script:PagePosts) {
            if ((Get-SaveStatus $Command) -ne 200) { $Command }
        }
        $Offenders | Should -BeNullOrEmpty
    }

    It 'does not save <_>, which CIPP schedules only for its own jobs' -ForEach 'Set-CIPPUserJITAdmin', 'New-CIPPGraphRetry' {
        Get-SaveStatus $_ | Should -Be 400
    }

    It 'does not save Set-CIPPSPOSiteBulk, which the standards call directly' {
        Get-SaveStatus 'Set-CIPPSPOSiteBulk' | Should -Be 400
    }
}
