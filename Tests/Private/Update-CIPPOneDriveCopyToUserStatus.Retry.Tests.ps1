# Pester tests for the one second copy Update-CIPPOneDriveCopyToUserStatus makes of a short OneDrive copy.
# The table is faked in memory so successive status calls see what earlier ones stored.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Update-CIPPOneDriveCopyToUserStatus.ps1'
    if (-not (Test-Path $FunctionPath)) { throw "Could not locate $FunctionPath" }

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($Filter, $TableName, $Property) }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force, $OperationType, $TableName) }
    function Update-CIPPAzDataTableEntity { param($Entity, [switch]$Force, $OperationType, $TableName) }
    function Get-CIPPSharePointLibraryCopyOperation { param($TenantFilter, $OperationId, $TableName) }
    function Get-CIPPSharePointCopyJobProgress { param($TenantFilter, $SourceSiteUrl, $CopyJobInfo) }
    function Start-CIPPOneDriveCopyToUser { param($TenantFilter, $Leaver, $Recipients, [bool]$IncludeVersionHistory, $StartedBy, $OperationId, $CopyFolderName, [switch]$NewFolderOnly, [double]$MinimumFreeFraction, [bool]$RetryShortCopy, $RetryOf, $Headers) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = [string]$Exception.Exception.Message } }

    . $FunctionPath
    function Get-Tenants { param($TenantFilter) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPOneDriveCopyTenantKey.ps1')

    $script:OpId = '11111111-2222-3333-4444-555555555555'
    $script:Bob = 'bbbbbbbb-0000-0000-0000-000000000001'
    $script:Carol = 'cccccccc-0000-0000-0000-000000000002'
    $script:Upns = @{ $script:Bob = 'bob@contoso.com'; $script:Carol = 'carol@contoso.com' }

    function New-Recipient([int]$Index, [string]$UserId, [string]$Upn, [string]$OperationId = $script:OpId, [string]$Folder = 'jane@contoso.com', [string]$StartError) {
        [pscustomobject]@{ Index = $Index; UserId = $UserId; UserPrincipalName = $Upn; FolderName = $Folder; SubOperationId = "$OperationId-r$Index"; JobCount = 3; StartError = $StartError }
    }
    # Seven files of ten bytes in three root items, so three jobs of two files each come up one file short.
    function New-OperationRow([string]$OperationId, [object[]]$Recipients, [bool]$RetryShortCopy, [string]$RetryOf, [int64]$AgeSeconds = 3600) {
        [pscustomobject]@{
            PartitionKey = 'contoso.com'; RowKey = $OperationId; Kind = 'Operation'; ETag = [guid]::NewGuid().Guid
            LeaverId = 'aaaaaaaa-0000-0000-0000-00000000000a'; LeaverUPN = 'jane@contoso.com'; StartedBy = 'admin@partner.com'
            StartedUtc = '2026-12-01T00:00:00Z'; StartedUnix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $AgeSeconds
            RootItemCount = 3; ExpectedBytes = 70; SourceFileCount = 7; SourceBytes = 70; IncludeVersionHistory = $false
            RetryShortCopy = $RetryShortCopy; RetryOf = $RetryOf
            Recipients = (ConvertTo-Json -InputObject @($Recipients) -Compress -Depth 4)
        }
    }
    function Set-Copy([object[]]$Recipients, [bool]$RetryShortCopy = $true, [string]$RetryOf = '', [int64]$AgeSeconds = 3600) {
        $script:Store = @{}
        $script:Store[$script:OpId] = New-OperationRow $script:OpId $Recipients $RetryShortCopy $RetryOf $AgeSeconds
    }
    function New-Progress([bool]$Complete, [int]$Files) {
        [pscustomobject]@{ IsComplete = $Complete; JobState = if ($Complete) { 0 } else { 4 }; ObjectsProcessed = $Files; TotalExpectedObjects = $Files; FilesCreated = $Files; BytesProcessed = $Files * 10; TotalErrors = 0; TotalWarnings = 0; ErrorMessages = @(); WarningMessages = @() }
    }
    # Copy is 'first' or 'retry'; Outcome is short (6 of 7 files), full (7 of 7) or running.
    function Set-Jobs([string]$Copy, [int]$Index, [string]$Outcome) {
        $Files = switch ($Outcome) { 'full' { @(3, 2, 2) } default { @(2, 2, 2) } }
        for ($j = 0; $j -lt 3; $j++) { $script:Progress["$Copy`:$Index-$j"] = New-Progress ($Outcome -ne 'running') $Files[$j] }
    }
    function Invoke-FakeUpdate($Entity, [bool]$Force) {
        foreach ($Item in @($Entity)) {
            $Existing = $script:Store[$Item.RowKey]
            if (-not $Existing) { throw 'ResourceNotFound' }
            if (-not $Force -and [string]$Item.ETag -ne [string]$Existing.ETag) { throw 'UpdateConditionNotSatisfied (412)' }
            foreach ($Prop in $Item.PSObject.Properties) { if ($Prop.Name -ne 'ETag') { $Existing | Add-Member -NotePropertyName $Prop.Name -NotePropertyValue $Prop.Value -Force } }
            $Existing | Add-Member -NotePropertyName ETag -NotePropertyValue ([guid]::NewGuid().Guid) -Force
        }
    }
    function Get-Retry { [string]$script:Store[$script:OpId].Retry | ConvertFrom-Json }
    function Invoke-Status([switch]$StartRetry, [int]$Max = 100) {
        Update-CIPPOneDriveCopyToUserStatus -TenantFilter 'contoso.com' -OperationId $script:OpId -MinimumIntervalSeconds 0 -MaxJobsPerCheck $Max -StartRetry:$StartRetry -Headers @{ 'x-ms-client-principal-name' = 'scheduler' }
    }
    function Set-RecordedRetry([int64]$AgeSeconds) {
        $Started = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $AgeSeconds
        $script:Store[$script:OpId] | Add-Member -NotePropertyName Retry -Force -NotePropertyValue "{`"OperationId`":`"99999999-0000-0000-0000-000000000009`",`"FolderName`":`"jane@contoso.com (second copy)`",`"Recipients`":[{`"UserPrincipalName`":`"bob@contoso.com`",`"UserId`":`"$($script:Bob)`"}],`"StartedUnix`":$Started,`"Error`":null}"
    }
}

Describe 'Update-CIPPOneDriveCopyToUserStatus second copy of a short copy' {
    BeforeEach {
        Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com'))
        $script:Progress = @{}
        Set-Jobs 'first' 0 'short'
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -match "RowKey eq '([^']+)'") { $script:Store[$Matches[1]] }
            elseif ($Filter -match "RowKey ge '([^']+)' and RowKey lt '([^']+)'") {
                $Low = $Matches[1]; $High = $Matches[2]
                $script:Store.Values | Where-Object { [string]::CompareOrdinal($_.RowKey, $Low) -ge 0 -and [string]::CompareOrdinal($_.RowKey, $High) -lt 0 }
            }
        }
        Mock Add-CIPPAzDataTableEntity {
            foreach ($Item in @($Entity)) {
                $Row = [pscustomobject]$Item
                $Row | Add-Member -NotePropertyName ETag -NotePropertyValue ([guid]::NewGuid().Guid) -Force
                $script:Store[$Item.RowKey] = $Row
            }
        }
        Mock Update-CIPPAzDataTableEntity { Invoke-FakeUpdate $Entity ([bool]$Force) }
        Mock Get-CIPPSharePointLibraryCopyOperation {
            $Op = $OperationId -replace '-r\d+$', ''
            $Index = [int]($OperationId -replace '.*-r', '')
            $Copy = if ($script:Store[$Op].RetryOf) { 'retry' } else { 'first' }
            [pscustomobject]@{ SourceSiteUrl = 'https://contoso-my.sharepoint.com/personal/jane'; CopyJobInfos = @(0..2 | ForEach-Object { [pscustomobject]@{ JobId = "$Copy`:$Index-$_" } }) }
        }
        Mock Get-CIPPSharePointCopyJobProgress { $script:Progress[$CopyJobInfo.JobId] ?? (New-Progress $false 0) }
        $script:RetryAtStart = $null
        Mock Start-CIPPOneDriveCopyToUser {
            $script:RetryAtStart = Get-Retry
            $Records = @(for ($i = 0; $i -lt @($Recipients).Count; $i++) { New-Recipient $i @($Recipients)[$i] $script:Upns[@($Recipients)[$i]] $OperationId $CopyFolderName })
            $script:Store[$OperationId] = New-OperationRow $OperationId $Records $RetryShortCopy $RetryOf 0
            [pscustomobject]@{ OperationId = $OperationId }
        }
        Mock Write-LogMessage { }
    }

    Context 'starting it' {
        It 'records the retry on the copy, then starts one complete copy into a new folder that never retries' {
            $Result = Invoke-Status -StartRetry
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly -ParameterFilter {
                $CopyFolderName -eq 'jane@contoso.com (second copy)' -and $NewFolderOnly -and $MinimumFreeFraction -eq 0.1 -and $RetryShortCopy -eq $false -and
                $RetryOf -eq $script:OpId -and $Leaver -eq 'aaaaaaaa-0000-0000-0000-00000000000a' -and $StartedBy -eq 'admin@partner.com' -and
                (@($Recipients) -join ',') -eq $script:Bob -and $OperationId -match '^[0-9a-f-]{36}$' -and $OperationId -ne $script:OpId -and
                $Headers.'x-ms-client-principal-name' -eq 'scheduler'
            }
            $script:RetryAtStart.FolderName | Should -Be 'jane@contoso.com (second copy)'
            $script:RetryAtStart.Recipients[0].UserId | Should -Be $script:Bob
            $script:RetryAtStart.Error | Should -BeNullOrEmpty
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly -ParameterFilter { $OperationId -eq $script:RetryAtStart.OperationId }
            Should -Invoke Update-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.Retry -and -not $Force -and $Entity.ETag }

            $Recipient = $Result.Recipients[0]
            $Recipient.State | Should -BeIn @('Queued', 'InProgress')
            $Recipient.IsComplete | Should -BeFalse
            $Recipient.FolderName | Should -Be 'jane@contoso.com (second copy)'
            $Recipient.FirstCopy.FolderName | Should -Be 'jane@contoso.com'
            $Recipient.FirstCopy.ItemsCopied | Should -Be 6
            $Recipient.Message | Should -BeLike '*jane@contoso.com came up short*jane@contoso.com (second copy)*'
            $Result.IsComplete | Should -BeFalse
            Should -Invoke Write-LogMessage -Times 0 -Exactly -ParameterFilter { $sev -eq 'Info' }
        }

        It 'reads InProgress, and starts nothing, without -StartRetry' {
            $Result = Invoke-Status
            $Result.State | Should -Be 'InProgress'
            $Result.Recipients[0].State | Should -Be 'InProgress'
            $Result.Recipients[0].IsComplete | Should -BeFalse
            $Result.Recipients[0].Message | Should -BeLike '*came up short: Copy finished, but copied 6 of 7 files.*second copy into a new folder*is about to start*'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
            $script:Store[$script:OpId].PSObject.Properties.Name | Should -Not -Contain 'Retry'
        }

        It 'never starts a second retry on later checks' {
            $null = Invoke-Status -StartRetry
            $null = Invoke-Status -StartRetry
            Set-Jobs 'retry' 0 'short'
            $null = Invoke-Status -StartRetry
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly
        }

        It 'starts none when another check claims it first' {
            Mock Update-CIPPAzDataTableEntity {
                if ($Entity.PSObject.Properties['Retry'] -and -not $Force) { $script:Store[$script:OpId].ETag = 'another-check' }
                Invoke-FakeUpdate $Entity ([bool]$Force)
            }
            $Result = Invoke-Status -StartRetry
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
            $Result.Recipients[0].State | Should -Be 'InProgress'
            $script:Store[$script:OpId].PSObject.Properties.Name | Should -Not -Contain 'Retry'
        }

        It 'starts none when the copy already records a retry by the time it is re-read' {
            Mock Get-CIPPAzDataTableEntity {
                $Row = $script:Store[$script:OpId]
                $script:Reads++
                if ($script:Reads -ge 2) { $Row | Add-Member -NotePropertyName Retry -NotePropertyValue '{"OperationId":"99999999-0000-0000-0000-000000000009"}' -Force }
                $Row
            } -ParameterFilter { $Filter -match "RowKey eq '$($script:OpId)'" }
            $script:Reads = 0
            $null = Invoke-Status -StartRetry
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
        }

        It 'records a refused retry, with links redacted, keeps the recipient Failed and never tries again' {
            Mock Start-CIPPOneDriveCopyToUser {
                throw [System.ArgumentException]::new('OneDrive copy not started. Recipient bob@contoso.com would have less than 10% of their OneDrive free after the copy. See https://contoso-my.sharepoint.com/x')
            }
            $Result = Invoke-Status -StartRetry
            $Retry = Get-Retry
            $Retry.Error | Should -BeLike '*less than 10%*'
            $Retry.Error | Should -Not -BeLike '*https://*'
            $Result.Recipients[0].State | Should -Be 'Failed'
            $Result.Recipients[0].Message | Should -BeLike '*came up short*second copy into a new folder, jane@contoso.com (second copy), could not start*less than 10%*'
            $Result.State | Should -Be 'Failed'
            Should -Invoke Write-LogMessage -ParameterFilter { $sev -eq 'Error' -and $message -like '*could not start*' }

            $Again = Invoke-Status -StartRetry
            $Again.Recipients[0].State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly
        }

        It 'reads InProgress, and saves no Failed, while a recorded second copy is still being started' {
            $script:Concurrent = $null
            Mock Start-CIPPOneDriveCopyToUser {
                $script:Concurrent = Invoke-Status
                $script:ConcurrentStored = $script:Store[$script:OpId].State
                $Records = @(for ($i = 0; $i -lt @($Recipients).Count; $i++) { New-Recipient $i @($Recipients)[$i] $script:Upns[@($Recipients)[$i]] $OperationId $CopyFolderName })
                $script:Store[$OperationId] = New-OperationRow $OperationId $Records $RetryShortCopy $RetryOf 0
                [pscustomobject]@{ OperationId = $OperationId }
            }
            $Licence = Invoke-Status -StartRetry
            $script:Concurrent.State | Should -Be 'InProgress'
            $script:Concurrent.IsComplete | Should -BeFalse
            $script:Concurrent.Recipients[0].Message | Should -BeLike '*second copy into a new folder, jane@contoso.com (second copy), is starting.'
            $script:ConcurrentStored | Should -Be 'InProgress'
            $Licence.State | Should -Not -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly
        }

        It 'counts a recorded second copy that never appeared as the one attempt: InProgress for an hour, then Failed' {
            Set-RecordedRetry 600
            $Soon = Invoke-Status -StartRetry
            $Soon.Recipients[0].State | Should -Be 'InProgress'
            $script:Store[$script:OpId].State | Should -Not -Be 'Failed'

            Set-RecordedRetry 3700
            $Later = Invoke-Status -StartRetry
            $Later.Recipients[0].State | Should -Be 'Failed'
            $Later.Recipients[0].Message | Should -BeLike '*second copy into a new folder, jane@contoso.com (second copy), did not start.'
            $Later.State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
        }

        It 'keeps the one attempt when the reply to the recording write is lost, and reports it once the hour has passed' {
            Mock Update-CIPPAzDataTableEntity {
                Invoke-FakeUpdate $Entity ([bool]$Force)
                if ($Entity.PSObject.Properties['Retry'] -and -not $Force) { throw 'The operation was canceled (timeout)' }
            }
            (Invoke-Status -StartRetry).Recipients[0].State | Should -Be 'InProgress'
            Mock Update-CIPPAzDataTableEntity { Invoke-FakeUpdate $Entity ([bool]$Force) }
            (Invoke-Status -StartRetry).Recipients[0].State | Should -Be 'InProgress'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly

            $Retry = Get-Retry
            $Retry.StartedUnix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 7200
            $script:Store[$script:OpId].Retry = ConvertTo-Json -InputObject $Retry -Compress -Depth 4
            $Again = Invoke-Status -StartRetry
            $Again.State | Should -Be 'Failed'
            $Again.Recipients[0].Message | Should -BeLike '*did not start.'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
        }

        It 'refuses the whole second copy when one person lacks the free-space margin, leaving everyone Failed' {
            Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com'), (New-Recipient 1 $script:Carol 'carol@contoso.com'))
            Set-Jobs 'first' 1 'short'
            Mock Start-CIPPOneDriveCopyToUser { throw [System.ArgumentException]::new('OneDrive copy not started. Recipient carol@contoso.com would have less than 10% of their OneDrive free after the copy.') }
            $Result = Invoke-Status -StartRetry
            @($Result.Recipients.State) | Should -Be @('Failed', 'Failed')
            $Result.State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly -ParameterFilter { (@($Recipients) -join ',') -eq "$($script:Bob),$($script:Carol)" }
            $null = Invoke-Status -StartRetry
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly
        }

        It 'counts an unreadable retry record as a retry made' -ForEach @(@{ Raw = 'not json' }, @{ Raw = '{"OperationId":"x"}' }) {
            $script:Store[$script:OpId] | Add-Member -NotePropertyName Retry -NotePropertyValue $Raw
            $Result = Invoke-Status -StartRetry
            $Result.Recipients[0].State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
        }

        It 'does not follow a retry id that is the copy itself' {
            $script:Store[$script:OpId] | Add-Member -NotePropertyName Retry -NotePropertyValue "{`"OperationId`":`"$($script:OpId)`",`"FolderName`":`"jane@contoso.com (second copy)`",`"Recipients`":[{`"UserId`":`"$($script:Bob)`"}]}"
            $Result = Invoke-Status -StartRetry
            $Result.Recipients[0].State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
        }

        It 'waits for every recipient to finish, then retries only the short ones together' {
            Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com'), (New-Recipient 1 $script:Carol 'carol@contoso.com'))
            Set-Jobs 'first' 1 'running'
            $First = Invoke-Status -StartRetry
            $First.Recipients[0].State | Should -Be 'InProgress'
            $First.Recipients[0].Message | Should -BeLike '*starts once the copies to the other recipients finish*'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly

            Set-Jobs 'first' 1 'full'
            $null = Invoke-Status -StartRetry
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly -ParameterFilter { (@($Recipients) -join ',') -eq $script:Bob }
        }
    }

    Context 'the second copy decides the state' {
        BeforeEach {
            $null = Invoke-Status -StartRetry
        }

        It 'Completed: the second folder holds the complete copy and the first is named as short' {
            Set-Jobs 'retry' 0 'full'
            $Result = Invoke-Status
            $Result.State | Should -Be 'Completed'
            $Result.AllCompleted | Should -BeTrue
            $Recipient = $Result.Recipients[0]
            $Recipient.State | Should -Be 'Completed'
            $Recipient.ItemsCopied | Should -Be 7
            $Recipient.FolderName | Should -Be 'jane@contoso.com (second copy)'
            $Recipient.FirstCopy.FolderName | Should -Be 'jane@contoso.com'
            $Recipient.FirstCopy.State | Should -Be 'Failed'
            $Recipient.FirstCopy.ItemsCopied | Should -Be 6
            $Recipient.Message | Should -BeLike 'Folder jane@contoso.com (second copy) holds the complete copy*first copy, in folder jane@contoso.com, came up short*'
        }

        It 'Failed: both copies came up short' {
            Set-Jobs 'retry' 0 'short'
            $Result = Invoke-Status -StartRetry
            $Result.State | Should -Be 'Failed'
            $Result.Recipients[0].State | Should -Be 'Failed'
            $Result.Recipients[0].Message | Should -BeLike 'Both copies came up short. Folder jane@contoso.com: *Folder jane@contoso.com (second copy): *'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly
        }

        It 'polls the second copy only within the job limit the caller gave' {
            $script:Seen = [System.Collections.Generic.List[string]]::new()
            Mock Get-CIPPSharePointCopyJobProgress { $script:Seen.Add($CopyJobInfo.JobId); $script:Progress[$CopyJobInfo.JobId] ?? (New-Progress $false 0) }
            $null = Invoke-Status -Max 2
            @($script:Seen).Count | Should -Be 2
        }

        It 'keeps the recipient InProgress when the second copy cannot be read this time' {
            Mock Get-CIPPSharePointLibraryCopyOperation { throw 'Table service unavailable at https://contoso.table.core.windows.net' } -ParameterFilter { $OperationId -like "$((Get-Retry).OperationId)-*" }
            $Result = Invoke-Status -StartRetry
            $Result.State | Should -Be 'InProgress'
            $Result.Recipients[0].State | Should -Be 'InProgress'
            $Result.Recipients[0].Message | Should -BeLike '*second copy*could not be read (Table service unavailable at `[url redacted`]); CIPP tries again at the next check.'
        }

        It 'fails the recipient, saying why, when the second copy exists but its jobs are missing' {
            Mock Get-CIPPSharePointLibraryCopyOperation { } -ParameterFilter { $OperationId -like "$((Get-Retry).OperationId)-*" }
            $Result = Invoke-Status -StartRetry
            $Result.State | Should -Be 'Failed'
            $Result.Recipients[0].Message | Should -BeLike '*second copy into a new folder, jane@contoso.com (second copy), started, but its copy jobs could not be found*'
        }

        It 'a missing second copy is Failed once the hour to start it has passed' {
            $Retry = Get-Retry
            $Retry.StartedUnix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 7200
            $script:Store[$script:OpId].Retry = ConvertTo-Json -InputObject $Retry -Compress -Depth 4
            $script:Store.Remove((Get-Retry).OperationId)
            (Invoke-Status).Recipients[0].State | Should -Be 'Failed'
        }
    }

    Context 'SharePoint errors' {
        It 'retries a copy whose SharePoint errors may not happen again' {
            $script:Progress['first:0-0'] = [pscustomobject]@{ IsComplete = $true; JobState = 0; ObjectsProcessed = 2; TotalExpectedObjects = 3; FilesCreated = 2; BytesProcessed = 20; TotalErrors = 1; TotalWarnings = 0; ErrorMessages = @('File: The operation timed out.'); WarningMessages = @() }
            $null = Invoke-Status -StartRetry
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 1 -Exactly
        }
    }

    Context 'polling budget' {
        It 'polls nothing and leaves the window unclaimed with no time left' {
            $Before = $script:Store[$script:OpId].LastCheckedUnix
            $null = Update-CIPPOneDriveCopyToUserStatus -TenantFilter 'contoso.com' -OperationId $script:OpId -MinimumIntervalSeconds 0 -PollBudgetSeconds 0
            Should -Invoke Get-CIPPSharePointCopyJobProgress -Times 0 -Exactly
            $script:Store[$script:OpId].LastCheckedUnix | Should -Be $Before
        }
    }

    Context 'not retried' {
        It 'the second copy itself, even when short' {
            Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com')) -RetryShortCopy $false -RetryOf '99999999-0000-0000-0000-000000000009'
            Set-Jobs 'retry' 0 'short'
            $Result = Invoke-Status -StartRetry
            $Result.Recipients[0].State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
        }

        It '<Case>' -ForEach @(
            @{ Case = 'a copy that did not ask for it'; Setup = { Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com')) -RetryShortCopy $false } }
            @{ Case = 'a document library destination'; Setup = { Set-Copy @((New-Recipient 0 'b!AbCdEf' 'contoso.sharepoint.com/sites/HR/Leavers')) } }
            @{ Case = 'a recipient whose copy failed to start'; Setup = { Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com' -StartError 'Copy failed to start: denied')) } }
            @{ Case = 'a copy older than 7 days'; Setup = { Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com')) -AgeSeconds (7 * 86400 + 60) } }
            @{ Case = 'a copy with no start time'; Setup = { Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com')); $script:Store[$script:OpId].StartedUnix = $null } }
            @{ Case = 'a copy started without source totals and no failed job'; Setup = { Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com')); $script:Store[$script:OpId].SourceFileCount = $null; $script:Store[$script:OpId].SourceBytes = $null } }
        ) {
            . $Setup
            $Result = Invoke-Status -StartRetry
            $Result.Recipients[0].State | Should -Be 'Failed'
            $Result.State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
            $script:Store[$script:OpId].PSObject.Properties.Name | Should -Not -Contain 'Retry'
        }

        It 'a person whose copy came up short while <Case> already failed for good' -ForEach @(
            @{ Case = 'a document library destination'; Other = { New-Recipient 1 'b!AbCdEf' 'contoso.sharepoint.com/sites/HR/Leavers' }; Jobs = $true }
            @{ Case = 'another recipient whose copy failed to start'; Other = { New-Recipient 1 $script:Carol 'carol@contoso.com' -StartError 'Copy failed to start: denied' }; Jobs = $false }
        ) {
            Set-Copy @((New-Recipient 0 $script:Bob 'bob@contoso.com'), (& $Other))
            if ($Jobs) { Set-Jobs 'first' 1 'short' }
            $Read = Invoke-Status
            $Read.State | Should -Be 'Failed'
            $Read.Recipients[0].State | Should -Be 'Failed'
            $Read.Recipients[0].Message | Should -Be 'Copy finished, but copied 6 of 7 files.'
            (Invoke-Status -StartRetry).State | Should -Be 'Failed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
            $script:Store[$script:OpId].PSObject.Properties.Name | Should -Not -Contain 'Retry'
        }

        It 'a copy whose SharePoint errors would happen again: <Reported>' -ForEach @(
            @{ Reported = 'File: The file name is too long.' }
            @{ Reported = 'File: This file type is blocked.' }
            @{ Reported = 'File: The file exceeds the maximum size.' }
        ) {
            $script:Progress['first:0-0'] = [pscustomobject]@{ IsComplete = $true; JobState = 0; ObjectsProcessed = 2; TotalExpectedObjects = 3; FilesCreated = 2; BytesProcessed = 20; TotalErrors = 1; TotalWarnings = 0; ErrorMessages = @($Reported); WarningMessages = @() }
            $Result = Invoke-Status -StartRetry
            $Result.State | Should -Be 'Failed'
            $Result.Recipients[0].Message | Should -BeLike '*No second copy is made: SharePoint reported errors a second copy would hit again*'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
            $script:Store[$script:OpId].PSObject.Properties.Name | Should -Not -Contain 'Retry'
        }

        It 'a copy that completed' {
            Set-Jobs 'first' 0 'full'
            (Invoke-Status -StartRetry).State | Should -Be 'Completed'
            Should -Invoke Start-CIPPOneDriveCopyToUser -Times 0 -Exactly
        }
    }
}
