# Saving a scheduled task takes the command from the request. The endpoint accepts the commands the scheduler
# form offers (CIPPCore functions tagged neither Internal nor Entrypoint), CIPP alerts and the report builder
# report, and answers 400 for anything else, and for a command on the scheduler's blocked list, without calling
# Get-Help or loading another module.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) $script:ExistingTask }
    function Update-AzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Add-CIPPScheduledTask { param($Task, $Headers, $Hidden, $DisallowDuplicateName, $DesiredStartTime, $RowKey, [switch]$RunNow) }
    function Write-LogMessage { param($headers, $API, $message, $Sev) }
    function Test-CippTenantInScope { param($Tenant) $true }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }
    function Resolve-CIPPCommand { param($Name) }
    function Get-CIPPSchedulerBlockedCommands { 'Get-FixtureBlocked' }

    $script:CoreFixture = New-Module -Name CIPPCore -ScriptBlock {
        function New-FixtureTask { param($TenantFilter) }
        function Get-FixtureBlocked { param($TenantFilter) }
        function Get-FixtureReport {
            <#
            .SYNOPSIS
                Help with no functionality tag.
            #>
            param($TenantFilter)
        }
        function Set-FixtureInternal {
            <#
            .FUNCTIONALITY
                Internal
            #>
            param($TenantFilter)
        }
        function Invoke-FixtureEntrypoint {
            <#
            .FUNCTIONALITY
                Entrypoint,AnyTenant
            #>
            param($Request)
        }
        function Write-FixtureTaggedWithText {
            <#
            .FUNCTIONALITY
            Internal
            #>
            #A comment directly under the help block becomes part of the tag.
        }
        function Push-ExecGenerateReportBuilderReport {
            <#
            .FUNCTIONALITY
                Entrypoint
            #>
            param($Item)
        }
        Set-Item -Path function:Get-FixtureFromScriptBlock -Value { 'no function definition to read' }
    }

    $ModuleRoot = Join-Path $TestDrive 'Modules'
    $null = New-Item -Path (Join-Path $ModuleRoot 'CippFixtureBackground') -ItemType Directory -Force
    Set-Content -Path (Join-Path $ModuleRoot 'CippFixtureBackground/CippFixtureBackground.psm1') -Value 'function Get-FixtureBackgroundData { param($TenantFilter) }'
    $script:OriginalModulePath = $env:PSModulePath
    $env:PSModulePath = $ModuleRoot + [System.IO.Path]::PathSeparator + $env:PSModulePath

    $script:CommandModules = @{
        'New-FixtureTask'                      = 'CIPPCore'
        'Get-FixtureBlocked'                   = 'CIPPCore'
        'Get-FixtureReport'                    = 'CIPPCore'
        'Set-FixtureInternal'                  = 'CIPPCore'
        'Invoke-FixtureEntrypoint'             = 'CIPPCore'
        'Write-FixtureTaggedWithText'          = 'CIPPCore'
        'Push-ExecGenerateReportBuilderReport' = 'CIPPCore'
        'Get-FixtureFromScriptBlock'           = 'CIPPCore'
        'Get-FixtureNotLoaded'                 = 'CIPPCore'
        'Get-CIPPAlertFixture'                 = 'CIPPAlerts'
        'Send-FixtureAlertHelper'              = 'CIPPAlerts'
    }

    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Scheduler/Invoke-AddScheduledItem.ps1') -Raw)))

    function Send {
        param($Body)
        Invoke-AddScheduledItem -Request ([pscustomobject]@{ Body = [pscustomobject]$Body; Query = @{}; Headers = @{} })
    }
}

AfterAll {
    $env:PSModulePath = $script:OriginalModulePath
    Remove-Module -ModuleInfo $script:CoreFixture -Force
}

Describe 'Invoke-AddScheduledItem command rule' {
    BeforeEach {
        $script:ExistingTask = $null
        $script:ResolvedModule = $null
        Mock Resolve-CIPPCommand {
            $Module = $script:ResolvedModule ?? $script:CommandModules[$Name]
            if ($Module) { [pscustomobject]@{ Name = $Name; ModuleName = $Module } }
        }
        Mock Add-CIPPScheduledTask { 'Task saved' }
        Mock Update-AzDataTableEntity { }
        Mock Write-LogMessage { }
        Mock Get-Help { }
        Mock Import-Module { }
    }

    AfterEach {
        Should -Invoke Get-Help -Times 0
        Should -Invoke Import-Module -Times 0
        Get-Module -Name CippFixtureBackground | Should -BeNullOrEmpty
    }

    Context 'commands a task may run' {
        It 'saves <Name>' -ForEach @(
            @{ Name = 'a CIPPCore command with no help'; Body = @{ Command = @{ value = 'New-FixtureTask' } }; Expected = 'New-FixtureTask' }
            @{ Name = 'a CIPPCore command whose help has no functionality tag'; Body = @{ Command = @{ value = 'Get-FixtureReport' } }; Expected = 'Get-FixtureReport' }
            @{ Name = 'a command sent as a plain string'; Body = @{ Command = 'New-FixtureTask' }; Expected = 'New-FixtureTask' }
            @{ Name = 'a CIPP alert, without reading its tag'; Body = @{ Command = @{ value = 'Get-CIPPAlertFixture' } }; Expected = 'Get-CIPPAlertFixture' }
            @{ Name = 'the report builder report, sent the way its page sends it'; Body = @{ command = @{ label = 'Generate Report Builder PDF'; value = 'Push-ExecGenerateReportBuilderReport' } }; Expected = 'Push-ExecGenerateReportBuilderReport' }
        ) {
            $Response = Send $Body

            $Response.StatusCode | Should -Be 200
            $Response.Body.Results | Should -Be 'Task saved'
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly -ParameterFilter { ($Task.Command.value ?? $Task.Command) -eq $Expected }
        }

        It 'saves an edit of an existing task that runs an offered command' {
            $script:ExistingTask = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Tenant = 'contoso.com'; Command = 'New-FixtureTask' }

            (Send @{ RowKey = 'task-1'; Command = @{ value = 'New-FixtureTask' } }).StatusCode | Should -Be 200
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly
        }
    }

    Context 'commands a task may not run' {
        It 'answers 400 for <Name>' -ForEach @(
            @{ Name = 'a CIPPCore command on the blocked list that the form offers'; Command = 'Get-FixtureBlocked' }
            @{ Name = 'a CIPPCore command tagged Internal'; Command = 'Set-FixtureInternal' }
            @{ Name = 'a CIPPCore command tagged Entrypoint'; Command = 'Invoke-FixtureEntrypoint' }
            @{ Name = 'a CIPPCore command whose tag is followed by other text'; Command = 'Write-FixtureTaggedWithText' }
            @{ Name = 'a CIPPCore command that is not loaded'; Command = 'Get-FixtureNotLoaded' }
            @{ Name = 'a CIPPCore command with no function definition to read'; Command = 'Get-FixtureFromScriptBlock' }
            @{ Name = 'a CIPPAlerts function that is not an alert'; Command = 'Send-FixtureAlertHelper' }
            @{ Name = 'a command that does not exist'; Command = 'Get-FixtureUnknown' }
        ) {
            $Response = Send @{ Command = @{ value = $Command } }

            $Response.StatusCode | Should -Be 400
            $Response.Body.Results | Should -BeLike "*'$Command' cannot be saved as a scheduled task*"
            Should -Invoke Add-CIPPScheduledTask -Times 0
            Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Warning' -and $message -like "*$Command" }
        }

        It 'answers 400 for a loaded, untagged command in <Module>' -ForEach @(
            @{ Module = 'CIPPStandards' }
            @{ Module = 'CIPPBaselines' }
            @{ Module = 'CIPPTests' }
            @{ Module = 'CIPPDB' }
            @{ Module = 'CippExtensions' }
            @{ Module = 'CIPPActivityTriggers' }
            @{ Module = 'CIPPHTTP' }
            @{ Module = 'AzBobbyTables' }
        ) {
            $script:ResolvedModule = $Module

            (Send @{ Command = @{ value = 'New-FixtureTask' } }).StatusCode | Should -Be 400
            Should -Invoke Add-CIPPScheduledTask -Times 0
        }

        It 'answers 400 for a command in a module that is not loaded and leaves it unloaded (resolved as <Module>)' -ForEach @(
            @{ Module = 'CIPPDB' }
            @{ Module = 'CIPPCore' }
        ) {
            $script:ResolvedModule = $Module

            (Send @{ Command = @{ value = 'Get-FixtureBackgroundData' } }).StatusCode | Should -Be 400
            Should -Invoke Add-CIPPScheduledTask -Times 0
        }

        It 'answers 400 for the report builder report name outside CIPPCore' {
            $script:ResolvedModule = 'CippExtensions'

            (Send @{ Command = @{ value = 'Push-ExecGenerateReportBuilderReport' } }).StatusCode | Should -Be 400
            Should -Invoke Add-CIPPScheduledTask -Times 0
        }

        It 'answers 400 when <Name>' -ForEach @(
            @{ Name = 'no command is sent'; Body = @{ Name = 'No command' } }
            @{ Name = 'the command is empty'; Body = @{ Command = @{ value = '' } } }
        ) {
            (Send $Body).StatusCode | Should -Be 400
            Should -Invoke Resolve-CIPPCommand -Times 0
            Should -Invoke Add-CIPPScheduledTask -Times 0
        }

        It 'answers 400 for an edit of an existing task that runs an internal command' {
            $script:ExistingTask = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Tenant = 'contoso.com'; Command = 'Set-FixtureInternal' }

            (Send @{ RowKey = 'task-1'; Command = @{ value = 'Set-FixtureInternal' } }).StatusCode | Should -Be 400
            Should -Invoke Add-CIPPScheduledTask -Times 0
        }

        It 'answers 400 when the function source does not parse' {
            Mock Get-Item { [pscustomobject]@{ ScriptBlock = [pscustomobject]@{ Ast = [pscustomobject]@{ Extent = [pscustomobject]@{ Text = "function New-FixtureTask {`n    param(`$TenantFilter" } } } } }

            (Send @{ Command = @{ value = 'New-FixtureTask' } }).StatusCode | Should -Be 400
            Should -Invoke Get-Item -Times 1 -Exactly
            Should -Invoke Add-CIPPScheduledTask -Times 0
        }
    }

    Context 'Run Now on an existing task' {
        It 'queues the task without checking its command' {
            $script:ExistingTask = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Tenant = 'contoso.com'; Command = 'Set-FixtureInternal' }

            $Response = Send @{ RowKey = 'task-1'; RunNow = $true }

            $Response.StatusCode | Should -Be 200
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly -ParameterFilter { $RunNow -and $RowKey -eq 'task-1' -and -not $Task }
            Should -Invoke Update-AzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -eq 'task-1' -and $Entity.ExecutedTime -eq '' }
            Should -Invoke Resolve-CIPPCommand -Times 0
            Should -Invoke Write-LogMessage -Times 0
        }

        It 'still queues a task stored earlier whose command can no longer be saved' {
            $script:ExistingTask = [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'task-1'; Tenant = 'contoso.com'; Command = 'Set-FixtureInternal' }

            (Send @{ RowKey = 'task-1'; Command = @{ value = 'Set-FixtureInternal' } }).StatusCode | Should -Be 400
            (Send @{ RowKey = 'task-1'; RunNow = $true }).StatusCode | Should -Be 200
            Should -Invoke Add-CIPPScheduledTask -Times 1 -Exactly -ParameterFilter { $RunNow -and $RowKey -eq 'task-1' }
        }
    }
}
