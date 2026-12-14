# Pester tests for the per-alert severity: stored on the scheduled task, then carried into the alert
# email, PSA ticket body and both webhook payload shapes. Unset means nothing is added anywhere.

BeforeAll {
    Add-Type -AssemblyName System.Web -ErrorAction SilentlyContinue
    $BackendRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

    function Get-CIPPTable { param($TableName) }
    function Get-CippTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($TableName, $Context, $Filter, $Property, $First) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Add-CippQueueMessage { param($Cmdlet, $Parameters) }
    function Get-CIPPSchedulerBlockedCommands { @() }
    function Resolve-CIPPCommand { param($Name) }
    function Get-CippRequestAllowedPermissions { }
    function Get-NormalizedError { param($Message) $Message }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $headers, $LogData) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPTextReplacement { param($Text, $TenantFilter, [switch]$EscapeForJson) $Text }
    function Send-CIPPAlert {
        param($Type, $Title, $HTMLContent, $JSONContent, $TenantFilter, $APIName, $SchemaSource, $InvokingCommand, [switch]$UseStandardizedSchema, $PsaTicketPriority)
    }

    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Get-CIPPScheduledTaskNextRun.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/ConvertTo-PSAHtml.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/GraphHelper/Get-AlertContentHash.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Tools/Get-CIPPPrivilegedUserTaskTarget.ps1')
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) $Value }
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPAlertEscalation.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Get-CIPPAlertSeverity.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Add-CIPPScheduledTask.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Send-CIPPScheduledTaskAlert.ps1')

    function Send-Task($PostExecution, $Severity, $Escalation) {
        $Task = [pscustomobject]@{ RowKey = 't1'; Name = 'Alert: Thing'; Command = 'Get-CIPPAlertThing'; PostExecution = $PostExecution; Parameters = '{}' }
        if ($Severity) { $Task | Add-Member -NotePropertyName Severity -NotePropertyValue $Severity }
        if ($Escalation) { $Task | Add-Member -NotePropertyName SeverityEscalation -NotePropertyValue $Escalation }
        Send-CIPPScheduledTaskAlert -Results $script:Rows -TaskInfo $Task -TenantFilter 'contoso.com' -TaskType 'Alert'
    }
}

Describe 'Alert severity' {
    Context 'saving the task' {
        BeforeEach {
            $script:Entity = $null
            Mock Get-CIPPTable { @{ Context = 'stub' } }
            Mock Get-CIPPAzDataTableEntity { $null }
            Mock Add-CIPPAzDataTableEntity { $script:Entity = $Entity }
            Mock Add-CippQueueMessage { $true }
            Mock Resolve-CIPPCommand { [pscustomobject]@{ Name = $Name; ModuleName = 'CIPPCore' } }
            Mock Get-CippRequestAllowedPermissions { , @('CIPP.Scheduler.ReadWrite') }
        }

        It 'stores the chosen severity on the task' -ForEach @('Informational', 'Low', 'Medium', 'High', 'Critical') {
            $Task = [pscustomobject]@{ Name = 'a'; Command = @{ value = 'Get-CIPPAlertThing' }; TenantFilter = 'contoso.onmicrosoft.com'; ScheduledTime = '0'; Severity = $_ }
            Add-CIPPScheduledTask -Task $Task -Hidden $true | Should -BeLike "Successfully*"
            $script:Entity.Severity | Should -Be $_
        }

        It 'unwraps a picker object' {
            $Task = [pscustomobject]@{ Name = 'a'; Command = @{ value = 'Get-CIPPAlertThing' }; TenantFilter = 'contoso.onmicrosoft.com'; ScheduledTime = '0'; Severity = @{ label = 'High'; value = 'High' } }
            Add-CIPPScheduledTask -Task $Task -Hidden $true | Should -BeLike "Successfully*"
            $script:Entity.Severity | Should -Be 'High'
        }

        It 'stores nothing when severity is blank or not one of the five' -ForEach @('', 'Urgent') {
            $Task = [pscustomobject]@{ Name = 'a'; Command = @{ value = 'Get-CIPPAlertThing' }; TenantFilter = 'contoso.onmicrosoft.com'; ScheduledTime = '0'; Severity = $_ }
            Add-CIPPScheduledTask -Task $Task -Hidden $true | Should -BeLike "Successfully*"
            $script:Entity.ContainsKey('Severity') | Should -BeFalse
        }
    }

    Context 'delivering the alert' {
        BeforeEach {
            $script:Sent = [System.Collections.Generic.List[object]]::new()
            Mock Get-CippTable { @{ TableName = $TableName } }
            Mock Get-CIPPTable { @{ TableName = $TableName } }
            Mock Get-Tenants { [pscustomobject]@{ customerId = 'customer-guid' } }
            Mock Write-LogMessage { }
            Mock Get-CIPPAzDataTableEntity {
                if ($TableName -eq 'SchedulerConfig') { return [pscustomobject]@{ UseStandardizedSchema = $script:Standardized } }
                if ($TableName -eq 'AlertRunHistory') { return $script:Runs }
                $null
            }
            Mock Send-CIPPAlert { $script:Sent.Add([pscustomobject]@{ Type = $Type; Html = $HTMLContent; Json = $JSONContent; PsaPriority = $PsaTicketPriority }) }
            $script:Rows = @([pscustomobject]@{ UserPrincipalName = 'a@contoso.com'; Message = 'x' })
        }

        It 'shows the severity in the email and PSA bodies' -ForEach @('email', 'psa') {
            $script:Standardized = $false
            Send-Task $_ 'High'
            $script:Sent[0].Html | Should -Match 'Severity: <strong>High</strong>'
        }

        It 'adds no severity line when unset' -ForEach @('email', 'psa') {
            $script:Standardized = $false
            Send-Task $_ $null
            $script:Sent[0].Html | Should -Not -Match 'Severity'
        }

        It 'includes severity in the standardized webhook payload, and omits it when unset' {
            $script:Standardized = $true
            Send-Task 'webhook' 'Critical'
            ($script:Sent[0].Json | ConvertFrom-Json).severity | Should -Be 'Critical'
            $script:Sent.Clear()
            Send-Task 'webhook' $null
            $script:Sent[0].Json | Should -Not -Match '"severity"'
        }

        It 'includes severity in the legacy webhook payload, and omits it when unset' {
            $script:Standardized = $false
            Send-Task 'webhook' 'Low'
            ($script:Sent[0].Json | ConvertFrom-Json).TaskInfo.Severity | Should -Be 'Low'
            $script:Sent.Clear()
            Send-Task 'webhook' $null
            $script:Sent[0].Json | Should -Not -Match 'Severity'
        }
    }
    Context 'escalation' {
        BeforeEach {
            $script:Sent = [System.Collections.Generic.List[object]]::new()
            $script:Standardized = $true
            Mock Get-CippTable { @{ TableName = $TableName } }
            Mock Get-CIPPTable { @{ TableName = $TableName } }
            Mock Get-Tenants { [pscustomobject]@{ customerId = 'customer-guid' } }
            Mock Write-LogMessage { }
            Mock Get-CIPPAzDataTableEntity {
                if ($TableName -eq 'SchedulerConfig') { return [pscustomobject]@{ UseStandardizedSchema = $script:Standardized } }
                if ($TableName -eq 'AlertRunHistory') { return $script:Runs }
                $null
            }
            Mock Send-CIPPAlert { $script:Sent.Add([pscustomobject]@{ Type = $Type; Html = $HTMLContent; Json = $JSONContent; PsaPriority = $PsaTicketPriority }) }
            $script:Rows = @([pscustomobject]@{ UserPrincipalName = 'a@contoso.com'; Message = 'x' })
            $script:Steps = '{"WindowHours":24,"Steps":[{"Count":3,"Severity":"Medium"},{"Count":10,"Severity":"High"}]}'
            $Now = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
            $script:Run = { param($HoursAgo, $New, $Continuing = 0) [pscustomobject]@{ ExecutedTime = [string]($Now - $HoursAgo * 3600); New = $New; Reopened = 0; Continuing = $Continuing } }
        }

        It 'picks the highest step the occurrences reach and never lowers the severity' {
            Get-CIPPAlertSeverity -Severity 'Low' -Escalation $script:Steps -Occurrences 2 | Should -Be 'Low'
            Get-CIPPAlertSeverity -Severity 'Low' -Escalation $script:Steps -Occurrences 3 | Should -Be 'Medium'
            Get-CIPPAlertSeverity -Severity 'Low' -Escalation $script:Steps -Occurrences 12 | Should -Be 'High'
            Get-CIPPAlertSeverity -Severity 'Critical' -Escalation $script:Steps -Occurrences 12 | Should -Be 'Critical'
            Get-CIPPAlertSeverity -Severity 'Low' -Escalation '' -Occurrences 12 | Should -Be 'Low'
        }

        It 'keeps every valid step in count order and holds the window to the minimum and the 30 day history' {
            $Posted = @{ WindowHours = 0.5; Steps = @(@{ Count = 10; Severity = @{ value = 'High' } }, @{ Count = 1; Severity = 'Low' }, @{ Count = 3; Severity = 'Medium' }, @{ Count = 5; Severity = 'Urgent' }, @{ Count = 20; Severity = 'Critical' }) }
            $Stored = ConvertTo-CIPPAlertEscalation -Escalation $Posted -MinimumHours 4 | ConvertFrom-Json
            $Stored.WindowHours | Should -Be 4
            $Stored.Steps.Count | Should -Be 3
            $Stored.Steps[2].Severity | Should -Be 'Critical'
            $Stored.Steps[0].Count | Should -Be 3
            $Stored.Steps[1].Severity | Should -Be 'High'
            (ConvertTo-CIPPAlertEscalation -Escalation @{ WindowHours = 5000; Steps = @(@{ Count = 2; Severity = 'High' }) } | ConvertFrom-Json).WindowHours | Should -Be 720
            ConvertTo-CIPPAlertEscalation -Escalation @{ WindowHours = 24; Steps = @() } | Should -BeNullOrEmpty
        }

        It 'raises the severity once the alert has notified often enough inside the window' {
            $script:Runs = @((& $script:Run 1 1), (& $script:Run 5 2), (& $script:Run 20 1), (& $script:Run 30 1), (& $script:Run 2 0 4))
            Send-Task 'webhook' 'Low' $script:Steps
            $Payload = $script:Sent[0].Json | ConvertFrom-Json
            $Payload.severity | Should -Be 'Medium'
            $Payload.configuredSeverity | Should -Be 'Low'
            $Payload.occurrences | Should -Be 3
        }

        It 'stays at the configured severity below the first step, and says so in the email when raised' {
            $script:Runs = @((& $script:Run 1 1), (& $script:Run 5 1))
            Send-Task 'email' 'Low' $script:Steps
            $script:Sent[0].Html | Should -Match 'Severity: <strong>Low</strong></p>'
            $script:Sent.Clear()
            $script:Runs = @((& $script:Run 1 1), (& $script:Run 5 1), (& $script:Run 6 1))
            Send-Task 'email' 'Low' $script:Steps
            $script:Sent[0].Html | Should -Match 'Severity: <strong>Medium</strong> \(raised from Low after 3 occurrences\)'
        }

        It 'raises the PSA ticket priority with the step reached, and leaves it alone below it' {
            $WithPriority = '{"WindowHours":24,"Steps":[{"Count":2,"Severity":"Medium","PsaTicketPriority":"3"},{"Count":4,"Severity":"High"},{"Count":6,"Severity":"Critical","PsaTicketPriority":"1"}]}'
            Get-CIPPAlertSeverity -Escalation $WithPriority -Occurrences 1 -PsaTicketPriority | Should -BeNullOrEmpty
            Get-CIPPAlertSeverity -Escalation $WithPriority -Occurrences 5 -PsaTicketPriority | Should -Be '3'
            Get-CIPPAlertSeverity -Escalation $WithPriority -Occurrences 6 -PsaTicketPriority | Should -Be '1'
            (ConvertTo-CIPPAlertEscalation -Escalation @{ WindowHours = 24; Steps = @(@{ Count = 2; Severity = 'High'; PsaTicketPriority = @{ value = 4 } }) } | ConvertFrom-Json).Steps[0].PsaTicketPriority | Should -Be '4'

            $script:Runs = @((& $script:Run 1 1), (& $script:Run 5 1))
            Send-Task 'psa' 'Low' $WithPriority
            $script:Sent[0].PsaPriority | Should -Be '3'
            $script:Sent.Clear()
            $script:Runs = @((& $script:Run 1 1))
            Send-Task 'psa' 'Low' $WithPriority
            $script:Sent[0].PsaPriority | Should -BeNullOrEmpty
        }

        It 'stores the escalation with the task, no shorter than its run interval' {
            $script:Entity = $null
            Mock Get-CIPPAzDataTableEntity { $null }
            Mock Add-CIPPAzDataTableEntity { $script:Entity = $Entity }
            Mock Add-CippQueueMessage { $true }
            Mock Resolve-CIPPCommand { [pscustomobject]@{ Name = $Name; ModuleName = 'CIPPCore' } }
            Mock Get-CippRequestAllowedPermissions { , @('CIPP.Scheduler.ReadWrite') }
            $Task = [pscustomobject]@{ Name = 'Alert: Thing'; Command = @{ value = 'Get-CIPPAlertThing' }; Parameters = @{}; ScheduledTime = 1; Recurrence = '1d'; TenantFilter = 'contoso.com'; Severity = 'Low'; SeverityEscalation = @{ WindowHours = 2; Steps = @(@{ Count = 3; Severity = 'High' }) } }
            Add-CIPPScheduledTask -Task $Task -hidden $false | Out-Null
            ($script:Entity.SeverityEscalation | ConvertFrom-Json).WindowHours | Should -Be 24
        }
    }
}
