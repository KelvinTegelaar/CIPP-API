BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function Get-CIPPBecReport { param($TenantFilter, $CaseId, $UserId, [switch]$IncludeResults) }
    function Set-CIPPBecReport { param($TenantFilter, $CaseId, $Properties, $Results, [switch]$Replace) }
    function New-CIPPBecCaseId { 'BEC-20260820120000-new001' }
    function Start-CIPPOrchestrator { param($InputObjectGuid, $InputObject, [switch]$CallerIsQueueTrigger) }
    function New-CIPPAsyncDeployment { param($JobId, $Names, $StepTitles, $Source, $TenantFilter) $JobId }
    function Get-CIPPAsyncDeployment { param($JobId) }
    function Set-CIPPAsyncDeploymentStatus { param($JobId, $Name, $Status, $Logs) }
    function Set-CIPPAsyncDeploymentStep { param($JobId, $Name, $StepIndex, $StepStatus, $Message) }
    function Add-CIPPRealtimeWatch { param($JobId, [switch]$Run) }
    function Write-LogMessage { param($message, $tenant, $API, $tenantId, $headers, $user, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Get-CIPPBecRunSteps.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/New-CIPPBecRunRequest.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Resolve-CIPPBecWindowRequest.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/ConvertTo-CIPPBecHostAddress.ps1')
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecBECCheck.ps1' | Select-Object -First 1
    . $FunctionPath.FullName

    function New-Request {
        param([hashtable]$Query = @{}, $Body = $null)
        [pscustomobject]@{
            Params  = [pscustomobject]@{ CIPPEndpoint = 'ExecBECCheck' }
            Headers = [pscustomobject]@{ 'x-ms-client-principal' = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes('{"userDetails":"tech@msp.com"}')); 'x-forwarded-for' = '[2001:db8::77]:51000, 10.0.0.1' }
            Query   = [pscustomobject]$Query
            Body    = $Body
        }
    }
    $script:Completed = [pscustomobject]@{ CaseId = 'BEC-20260810000000-old001'; RowKey = 'BEC-20260810000000-old001'; Status = 'Completed'; Scope = 'Quick'; ExtractedAt = '2026-08-10T00:10:00Z'; RequestedBy = 'tech@msp.com'; Containment = @(); EvidenceSha256 = $null; EvidenceCreatedAt = $null; Results = [pscustomobject]@{ CaseId = 'BEC-20260810000000-old001'; NewRules = @() } }
}

Describe 'Invoke-ExecBECCheck' {
    BeforeEach {
        Mock Set-CIPPBecReport { }
        Mock Start-CIPPOrchestrator { }
        Mock New-CIPPAsyncDeployment { $JobId }
        Mock Get-CIPPAsyncDeployment { @() }
        Mock Set-CIPPAsyncDeploymentStatus { }
        Mock Set-CIPPAsyncDeploymentStep { }
        Mock Add-CIPPRealtimeWatch { }
        Mock Write-LogMessage { }
    }

    Context 'loading the page (GET without a GUID never starts a run)' {
        It 'reports that the user has no runs, and queues nothing' {
            Mock Get-CIPPBecReport { @() }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com' }) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            $Response.Body.GUID | Should -BeNullOrEmpty
            $Response.Body.NoRuns | Should -BeTrue
            Should -Invoke Start-CIPPOrchestrator -Times 0
            Should -Invoke Set-CIPPBecReport -Times 0
        }

        It 'returns the latest existing run without queueing' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com' }) -TriggerMetadata $null
            $Response.Body.GUID | Should -Be 'BEC-20260810000000-old001'
            $Response.Body.Status | Should -Be 'Completed'
            Should -Invoke Start-CIPPOrchestrator -Times 0
            Should -Invoke Set-CIPPBecReport -Times 0
        }

        It 'ignores failed runs when looking for the latest, still without queueing' {
            Mock Get-CIPPBecReport { @([pscustomobject]@{ CaseId = 'BEC-x'; Status = 'Error' }) }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com' }) -TriggerMetadata $null
            $Response.Body.NoRuns | Should -BeTrue
            Should -Invoke Start-CIPPOrchestrator -Times 0
        }

        It 'fails cleanly without a userid' {
            Mock Get-CIPPBecReport { @() }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com' }) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 500
            $Response.Body.Error | Should -Match 'userid'
        }
    }

    Context 'starting a run' {
        It 'POST queues the investigation: history row, progress job keyed on the case id, orchestration, and returns the case id as GUID' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com' })) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            $Response.Body.GUID | Should -Be 'BEC-20260820120000-new001'
            $Response.Body.Status | Should -Be 'Waiting'
            Should -Invoke Set-CIPPBecReport -Times 1 -ParameterFilter { $Replace.IsPresent -and $Properties.Status -eq 'Waiting' -and $Properties.UserId -eq 'u1' -and $Properties.RequestedBy -eq 'tech@msp.com' -and $CaseId -eq 'BEC-20260820120000-new001' }
            Should -Invoke New-CIPPAsyncDeployment -Times 1 -ParameterFilter { $JobId -eq 'BEC-20260820120000-new001' -and $Names -contains 'user@contoso.com' -and @($StepTitles).Count -eq 15 -and $Source -eq 'BEC' }
            Should -Invoke Start-CIPPOrchestrator -Times 1 -ParameterFilter { $InputObject.Sequential -and @($InputObject.Batch).Count -eq 15 -and $InputObject.Batch[0].FunctionName -eq 'BECRun' -and $InputObject.Batch[0].Step -eq 'AuditLog' -and $InputObject.Batch[0].CaseId -eq 'BEC-20260820120000-new001' -and $InputObject.Batch[0].UserID -eq 'u1' -and $InputObject.Batch[0].RequestedFromIP -eq '2001:db8::77' }
            Should -Invoke Set-CIPPBecReport -Times 1 -ParameterFilter { $Properties.RequestedFromIP -eq '2001:db8::77' } -Because "the requester's first x-forwarded-for hop, without port or brackets, is recorded as the technician's address"
        }

        It 'passes a chosen window (1-30 days) to the run and records it on the case' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowDays = 14 })) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            Should -Invoke Start-CIPPOrchestrator -Times 1 -ParameterFilter { $InputObject.Batch[0].WindowDays -eq 14 }
            Should -Invoke Set-CIPPBecReport -Times 1 -ParameterFilter { $Properties.WindowDays -eq 14 }
        }

        It 'leaves the window to the run when none (or an empty one) is given' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowDays = '' })) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            Should -Invoke Start-CIPPOrchestrator -Times 1 -ParameterFilter { -not $InputObject.Batch[0].ContainsKey('WindowDays') }
        }

        It 'refuses a window over 30 days, under one, or not a number, without queueing' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            foreach ($Bad in @(31, 0, 'soon')) {
                $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowDays = $Bad })) -TriggerMetadata $null
                $Response.StatusCode | Should -Be 400
                $Response.Body.Error | Should -Match 'windowDays'
            }
            Should -Invoke Start-CIPPOrchestrator -Times 0
        }

        It 'passes an hour preset (1-23 hours) to the run and records it on the case' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowHours = 4 })) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            Should -Invoke Start-CIPPOrchestrator -Times 1 -ParameterFilter { $InputObject.Batch[0].WindowHours -eq 4 -and -not $InputObject.Batch[0].ContainsKey('WindowDays') }
            Should -Invoke Set-CIPPBecReport -Times 1 -ParameterFilter { $Properties.WindowHours -eq 4 }
        }

        It 'refuses an hour preset outside 1-23' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            foreach ($Bad in @(0, 24, 'soon')) {
                $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowHours = $Bad })) -TriggerMetadata $null
                $Response.StatusCode | Should -Be 400
                $Response.Body.Error | Should -Match 'windowHours'
            }
            Should -Invoke Start-CIPPOrchestrator -Times 0
        }

        It 'passes a custom range as UTC, with and without an end' {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $From = [datetime]::UtcNow.AddDays(-2)
            $To = [datetime]::UtcNow.AddDays(-1)
            # an offset is converted to UTC
            $FromText = [DateTimeOffset]::new($From).ToOffset([timespan]::FromHours(2)).ToString('yyyy-MM-ddTHH:mm:sszzz')
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowStart = $FromText; windowEnd = $To.ToString('o') })) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            Should -Invoke Start-CIPPOrchestrator -Times 1 -ParameterFilter { $InputObject.Batch[0].WindowStart -eq $From.ToString('yyyy-MM-ddTHH:mm:ss.0000000Z') -and $InputObject.Batch[0].WindowEnd -eq $To.ToString('o') }
            Should -Invoke Set-CIPPBecReport -Times 1 -ParameterFilter { $Properties.WindowStart -and $Properties.WindowEnd }

            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowStart = $From.ToString('o') })) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            Should -Invoke Start-CIPPOrchestrator -Times 1 -ParameterFilter { $InputObject.Batch[0].WindowStart -eq $From.ToString('o') -and -not $InputObject.Batch[0].ContainsKey('WindowEnd') }
        }

        It 'refuses a bad custom range: <Case>' -ForEach @(
            @{ Case = 'unparseable start'; Start = 'yesterday-ish'; End = $null; Match = 'windowStart must be an ISO 8601' }
            @{ Case = 'unparseable end'; Start = 'past:2'; End = 'soonish'; Match = 'windowEnd must be an ISO 8601' }
            @{ Case = 'end before start'; Start = 'past:1'; End = 'past:2'; Match = 'before windowEnd' }
            @{ Case = 'end in the future'; Start = 'past:1'; End = 'future'; Match = 'future' }
            @{ Case = 'start over 30 days ago'; Start = 'past:31'; End = $null; Match = '30 days' }
            @{ Case = 'shorter than 15 minutes'; Start = 'minutes:10'; End = $null; Match = '15 minutes' }
            @{ Case = 'end without a start'; Start = $null; End = 'past:1'; Match = 'needs a windowStart' }
        ) {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $Resolve = { param($Spec) switch -Regex ($Spec) { '^past:(\d+)$' { [datetime]::UtcNow.AddDays(-[int]$Matches[1]).ToString('o') } '^minutes:(\d+)$' { [datetime]::UtcNow.AddMinutes(-[int]$Matches[1]).ToString('o') } '^future$' { [datetime]::UtcNow.AddHours(2).ToString('o') } default { $Spec } } }
            $Body = [pscustomobject]@{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com'; windowStart = (& $Resolve $Start); windowEnd = (& $Resolve $End) }
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body $Body) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 400
            $Response.Body.Error | Should -Match $Match
            Should -Invoke Start-CIPPOrchestrator -Times 0
        }

        It 'refuses a mixture of window forms: <Case>' -ForEach @(
            @{ Case = 'days and hours'; Extra = @{ windowDays = 7; windowHours = 4 } }
            @{ Case = 'days and a range'; Extra = @{ windowDays = 7; windowStart = 'past' } }
            @{ Case = 'hours and a range end'; Extra = @{ windowHours = 4; windowEnd = 'past' } }
        ) {
            Mock Get-CIPPBecReport { @($script:Completed) }
            $Body = @{ tenantFilter = 'contoso.com'; userid = 'u1'; userName = 'user@contoso.com' }
            foreach ($Key in $Extra.Keys) { $Body[$Key] = if ($Extra[$Key] -eq 'past') { [datetime]::UtcNow.AddDays(-1).ToString('o') } else { $Extra[$Key] } }
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]$Body)) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 400
            $Response.Body.Error | Should -Match 'only one of'
            Should -Invoke Start-CIPPOrchestrator -Times 0
        }

        It 'POST without a userid fails cleanly and queues nothing' {
            $Response = Invoke-ExecBECCheck -Request (New-Request -Body ([pscustomobject]@{ tenantFilter = 'contoso.com'; userid = '' })) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 500
            Should -Invoke Start-CIPPOrchestrator -Times 0
        }
    }

    Context 'polling a run' {
        It 'reports Waiting with the live progress while the run is queued or running' {
            $Started = (Get-Date).ToUniversalTime().AddMinutes(-2).ToString('o')
            Mock Get-CIPPBecReport { [pscustomobject]@{ CaseId = 'BEC-w'; Status = 'Running'; Scope = 'Full'; RequestedAt = (Get-Date).ToUniversalTime().AddMinutes(-3).ToString('o'); RequestedBy = 'tech@msp.com'; StartedAt = $Started } }
            Mock Get-CIPPAsyncDeployment { @([pscustomobject]@{ Name = 'user@contoso.com'; Status = 'running'; LastUpdate = [DateTimeOffset]::UtcNow.AddMinutes(-1); Steps = @([pscustomobject]@{ Title = 'Audit log'; Status = 'succeeded'; Message = 'Done' }, [pscustomobject]@{ Title = 'Sign-ins'; Status = 'running'; Message = 'Reading sign-ins' }); Logs = '' }) }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; GUID = 'BEC-w' }) -TriggerMetadata $null
            $Response.Body.Waiting | Should -BeTrue
            $Response.Body.CaseId | Should -Be 'BEC-w'
            $Response.Body.Status | Should -Be 'Running'
            $Response.Body.StartedAt | Should -Be $Started
            $Response.Body.Progress.Status | Should -Be 'running'
            @($Response.Body.Progress.Steps).Count | Should -Be 2
            $Response.Body.Progress.Steps[1].Status | Should -Be 'running'
            Should -Invoke Get-CIPPBecReport -Times 1 -ParameterFilter { $CaseId -eq 'BEC-w' -and $IncludeResults.IsPresent }
            Should -Invoke Get-CIPPAsyncDeployment -Times 1 -ParameterFilter { $JobId -eq 'BEC-w' }
            Should -Invoke Set-CIPPBecReport -Times 0
            Should -Invoke Add-CIPPRealtimeWatch -Times 1 -Exactly -ParameterFilter { $JobId -eq 'BEC-w' } -Because 'the reader follows the case live from here instead of polling'
        }

        It 'returns containment already run against the case while it is still running' {
            Mock Get-CIPPBecReport { [pscustomobject]@{ CaseId = 'BEC-w'; Status = 'Running'; StartedAt = (Get-Date).ToUniversalTime().ToString('o'); Containment = @([pscustomobject]@{ At = '2026-08-20T12:00:00Z'; By = 'tech@msp.com'; Actions = @('RevokeSessions') }) } }
            Mock Get-CIPPAsyncDeployment { @() }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; GUID = 'BEC-w' }) -TriggerMetadata $null
            $Response.Body.Waiting | Should -BeTrue
            @($Response.Body.Containment).Count | Should -Be 1
            $Response.Body.Containment[0].Actions | Should -Be @('RevokeSessions')
        }

        It 'keeps a quiet run waiting however long its phase has been running' {
            Mock Get-CIPPBecReport { [pscustomobject]@{ CaseId = 'BEC-slow'; Status = 'Running'; RequestedAt = (Get-Date).ToUniversalTime().AddMinutes(-50).ToString('o'); StartedAt = (Get-Date).ToUniversalTime().AddMinutes(-45).ToString('o') } }
            Mock Get-CIPPAsyncDeployment { @([pscustomobject]@{ Name = 'user@contoso.com'; Status = 'running'; LastUpdate = [DateTimeOffset]::UtcNow.AddMinutes(-35); Steps = @([pscustomobject]@{ Title = 'Attacker IPs'; Status = 'running'; Message = '' }); Logs = '' }) }
            (Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; GUID = 'BEC-slow' }) -TriggerMetadata $null).Body.Waiting | Should -BeTrue
            Should -Invoke Set-CIPPBecReport -Times 0
            Should -Invoke Set-CIPPAsyncDeploymentStatus -Times 0
        }

        It 'reports Waiting without progress when the job rows are missing' {
            Mock Get-CIPPBecReport { [pscustomobject]@{ CaseId = 'BEC-w'; Status = 'Waiting'; Scope = 'Quick' } }
            Mock Get-CIPPAsyncDeployment { @() }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; GUID = 'BEC-w' }) -TriggerMetadata $null
            $Response.Body.Waiting | Should -BeTrue
            $Response.Body.Progress | Should -BeNullOrEmpty
        }

        It 'returns the results payload with a Run header once completed' {
            Mock Get-CIPPBecReport { $script:Completed }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; GUID = 'BEC-20260810000000-old001' }) -TriggerMetadata $null
            $Response.Body.CaseId | Should -Be 'BEC-20260810000000-old001'
            $Response.Body.Run.Status | Should -Be 'Completed'
            $Response.Body.Run.RequestedBy | Should -Be 'tech@msp.com'
            $Response.Body.PSObject.Properties.Name | Should -Contain 'NewRules'
        }

        It 'accepts caseId as the explicit form of GUID' {
            Mock Get-CIPPBecReport { $script:Completed }
            $Response = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; caseId = 'BEC-20260810000000-old001' }) -TriggerMetadata $null
            $Response.Body.Run.CaseId | Should -Be 'BEC-20260810000000-old001'
        }

        It 'surfaces a failed run and an unknown case id as errors, not as Waiting' {
            Mock Get-CIPPBecReport { [pscustomobject]@{ CaseId = 'BEC-e'; Status = 'Error'; ErrorMessage = 'boom'; Scope = 'Quick' } }
            Mock Get-CIPPAsyncDeployment { @([pscustomobject]@{ Name = 'user@contoso.com'; Status = 'failed'; Steps = @([pscustomobject]@{ Title = 'Audit log'; Status = 'failed'; Message = 'boom' }); Logs = 'boom' }) }
            $Failed = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; GUID = 'BEC-e' }) -TriggerMetadata $null
            $Failed.Body.Waiting | Should -BeFalse
            $Failed.Body.Error | Should -Be 'boom'
            $Failed.Body.Progress.Status | Should -Be 'failed' -Because 'the page shows which phase failed'
            Mock Get-CIPPBecReport { $null }
            $Missing = Invoke-ExecBECCheck -Request (New-Request @{ tenantFilter = 'contoso.com'; GUID = 'BEC-missing' }) -TriggerMetadata $null
            $Missing.Body.Waiting | Should -BeFalse
            $Missing.Body.Error | Should -Match 'not found'
        }
    }
}
