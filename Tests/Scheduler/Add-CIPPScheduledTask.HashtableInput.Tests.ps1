# Callers that pass the task or its Parameters as a hashtable must be stored the same as a
# [pscustomobject]: a future ScheduledTime kept as a Unix-time string, and the real parameter keys.

BeforeAll {
    . (Join-Path $PSScriptRoot '../../Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    # Outside a request, as background callers run.
    function Get-CippRequestAllowedPermissions { }
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Add-CIPPScheduledTask.ps1'
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPScheduledTaskNextRun.ps1')

    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CippQueueMessage { param($Cmdlet, $Parameters) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function Resolve-CIPPCommand { param($Name) }
    function Get-NormalizedError { param($Message) $Message }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant, $tenantid, $LogData) }

    . $FunctionPath

    $script:Future = [string][int64]([DateTimeOffset]::UtcNow.AddDays(30).ToUnixTimeSeconds())
}

Describe 'Add-CIPPScheduledTask hashtable input' {
    BeforeEach {
        $script:CapturedEntity = $null
        Mock -CommandName Get-CIPPTable -MockWith { @{ Context = 'stub' } }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $null }
        Mock -CommandName Add-CIPPAzDataTableEntity -MockWith { $script:CapturedEntity = $Entity }
        Mock -CommandName Resolve-CIPPCommand -MockWith { [pscustomobject]@{ Name = $Name; ModuleName = 'CIPPCore' } }
    }

    It 'keeps a future ScheduledTime from a hashtable task' {
        Add-CIPPScheduledTask -Task @{
            Name          = 'Hashtable task'
            Command       = @{ value = 'Write-LogMessage' }
            TenantFilter  = 'contoso.onmicrosoft.com'
            Parameters    = [pscustomobject]@{ message = 'hi' }
            ScheduledTime = $script:Future
        }

        $script:CapturedEntity.ScheduledTime | Should -BeOfType [string]
        $script:CapturedEntity.ScheduledTime | Should -Be $script:Future
    }

    It 'stores the keys of hashtable Parameters' {
        Add-CIPPScheduledTask -Task ([pscustomobject]@{
                Name          = 'Hashtable parameters'
                Command       = @{ value = 'Write-LogMessage' }
                TenantFilter  = 'contoso.onmicrosoft.com'
                Parameters    = @{ message = 'hi'; Sev = 'Info' }
                ScheduledTime = $script:Future
            })

        $Stored = $script:CapturedEntity.Parameters | ConvertFrom-Json -AsHashtable
        $Stored.Keys | Sort-Object | Should -Be @('message', 'Sev')
        $Stored.message | Should -Be 'hi'
    }

    It 'keeps a one-item list parameter a list, as the alert form posts a single multi-select pick' {
        $Body = '{"InputValue":[{"label":"Microsoft Graph","value":"00000003-0000-0000-c000-000000000000"}]}' | ConvertFrom-Json
        Add-CIPPScheduledTask -Task ([pscustomobject]@{
                Name          = 'Single pick'
                Command       = @{ value = 'Write-LogMessage' }
                TenantFilter  = 'contoso.onmicrosoft.com'
                Parameters    = $Body
                ScheduledTime = $script:Future
            })

        $Stored = $script:CapturedEntity.Parameters | ConvertFrom-Json -AsHashtable
        , $Stored.InputValue | Should -BeOfType [System.Object[]]
        $Stored.InputValue.Count | Should -Be 1
        $Stored.InputValue[0].value | Should -Be '00000003-0000-0000-c000-000000000000'
    }

    It 'stores ScheduledTime as a string when re-queuing with RunNow' {
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
            [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'abc'; Name = 'Existing'; ScheduledTime = $script:Future; TaskState = 'Completed' }
        }
        Mock -CommandName Add-CippQueueMessage -MockWith { $true }

        Add-CIPPScheduledTask -RunNow -RowKey 'abc'

        $script:CapturedEntity.ScheduledTime | Should -BeOfType [string]
        [int64]$script:CapturedEntity.ScheduledTime | Should -BeLessThan ([int64]$script:Future)
    }

    It 'looks up a re-queued task by its exact RowKey, even one containing quotes' {
        Mock -CommandName Add-CippQueueMessage -MockWith { $true }

        $null = Add-CIPPScheduledTask -RunNow -RowKey "n' or RowKey eq 'victim"

        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Filter -eq "PartitionKey eq 'ScheduledTask' and RowKey eq 'n'' or RowKey eq ''victim'" }
    }

    It 'keeps a recurring task on its slots when re-queuing with RunNow' {
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
            [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 'abc'; Name = 'Existing'; ScheduledTime = $script:Future; Recurrence = '1h'; TaskState = 'Planned' }
        }
        Mock -CommandName Add-CippQueueMessage -MockWith { $true }

        Add-CIPPScheduledTask -RunNow -RowKey 'abc'

        $Stored = [int64]$script:CapturedEntity.ScheduledTime
        $Stored | Should -BeLessOrEqual ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
        (([int64]$script:Future - $Stored) % 3600) | Should -Be 0
    }

    It 'doubles single quotes in the name when checking for a duplicate' {
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $null }

        $null = Add-CIPPScheduledTask -DisallowDuplicateName $true -Task ([pscustomobject]@{
                Name          = "Add Group Member: sseck@contoso.com -> Bob's Team"
                Command       = @{ value = 'Write-LogMessage' }
                TenantFilter  = 'contoso.onmicrosoft.com'
                Parameters    = [pscustomobject]@{ message = 'hi' }
                ScheduledTime = $script:Future
            })

        Should -Invoke Get-CIPPAzDataTableEntity -ParameterFilter { $Filter -like "*Name eq 'Add Group Member: sseck@contoso.com -> Bob''s Team' and*" }
        $script:CapturedEntity.Name | Should -Be "Add Group Member: sseck@contoso.com -> Bob's Team"
    }
}
