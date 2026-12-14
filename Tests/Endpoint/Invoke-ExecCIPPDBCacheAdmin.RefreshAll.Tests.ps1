BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $AdminPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules/CIPPHTTP') -Recurse -Filter 'Invoke-ExecCIPPDBCacheAdmin.ps1' -File | Select-Object -First 1 -ExpandProperty FullName
    $OrchPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules/CIPPCore') -Recurse -Filter 'Start-CIPPDBCacheOrchestrator.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function Get-Tenants { }
    function New-CippQueueEntry { param($Name, $TotalTasks) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    function Get-CippErrorStatusCode { param($ErrorRecord) [System.Net.HttpStatusCode]::InternalServerError }

    . $OrchPath
    . $AdminPath
}

Describe 'Start-CIPPDBCacheOrchestrator' {
    BeforeEach {
        $script:Orchestration = $null
        Mock Get-Tenants {
            @(
                [pscustomobject]@{ defaultDomainName = 'a.com' }
                [pscustomobject]@{ defaultDomainName = 'b.com' }
            )
        }
        Mock New-CippQueueEntry { [pscustomobject]@{ RowKey = 'queue-42' } }
        Mock Start-CIPPOrchestrator { $script:Orchestration = $InputObject; 'Craft-CIPPDBCacheOrchestrator-queue-42' }
        Mock Write-LogMessage { }
    }

    It 'queues at low priority with no collision and returns run metadata' {
        $Run = Start-CIPPDBCacheOrchestrator

        $script:Orchestration.OrchestratorName | Should -Be 'CIPPDBCacheOrchestrator'
        $script:Orchestration.AllowCollision | Should -BeFalse
        $script:Orchestration.Priority | Should -Be 10
        $Run.Skipped | Should -BeFalse
        $Run.QueueId | Should -Be 'queue-42'
        $Run.InstanceId | Should -Be 'Craft-CIPPDBCacheOrchestrator-queue-42'
        $Run.TenantCount | Should -Be 2
    }

    It 'reports skipped with null QueueId when a run is already active' {
        Mock Start-CIPPOrchestrator { 'Craft-CIPPDBCacheOrchestrator-queue-42-Skipped' }

        $Run = Start-CIPPDBCacheOrchestrator

        $Run.Skipped | Should -BeTrue
        $Run.QueueId | Should -BeNullOrEmpty
        $Run.TenantCount | Should -Be 2
    }

    It 'returns nothing when no tenants exist' {
        Mock Get-Tenants { @() }

        $Run = Start-CIPPDBCacheOrchestrator

        $Run | Should -BeNullOrEmpty
        Should -Not -Invoke Start-CIPPOrchestrator
    }
}

Describe 'Invoke-ExecCIPPDBCacheAdmin RefreshAll' {
    BeforeEach {
        $script:LoggedTenant = $null
        Mock Write-LogMessage { $script:LoggedTenant = $tenant }
    }

    It 'returns 200 and metadata when a full refresh starts' {
        Mock Start-CIPPDBCacheOrchestrator {
            [pscustomobject]@{ InstanceId = 'inst-1'; QueueId = 'queue-1'; Skipped = $false; TenantCount = 5 }
        }

        $Response = Invoke-ExecCIPPDBCacheAdmin -Request ([pscustomobject]@{
                Headers = @{}
                Body    = [pscustomobject]@{ Action = 'RefreshAll'; TenantFilter = 'AllTenants' }
            }) -TriggerMetadata ([pscustomobject]@{ FunctionName = 'ExecCIPPDBCacheAdmin' })

        [int]$Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -Match '5 tenants'
        $Response.Body.Metadata.QueueId | Should -Be 'queue-1'
        $Response.Body.Metadata.InstanceId | Should -Be 'inst-1'
    }

    It 'returns 200 with a skipped message when a refresh is already running' {
        Mock Start-CIPPDBCacheOrchestrator {
            [pscustomobject]@{ InstanceId = 'inst-1-Skipped'; QueueId = $null; Skipped = $true; TenantCount = 5 }
        }

        $Response = Invoke-ExecCIPPDBCacheAdmin -Request ([pscustomobject]@{
                Headers = @{}
                Body    = [pscustomobject]@{ Action = 'RefreshAll'; TenantFilter = 'AllTenants' }
            }) -TriggerMetadata ([pscustomobject]@{ FunctionName = 'ExecCIPPDBCacheAdmin' })

        [int]$Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -Match 'already running'
        $Response.Body.Metadata.QueueId | Should -BeNullOrEmpty
    }

    It 'returns 404 when no tenants are found' {
        Mock Start-CIPPDBCacheOrchestrator { $null }

        $Response = Invoke-ExecCIPPDBCacheAdmin -Request ([pscustomobject]@{
                Headers = @{}
                Body    = [pscustomobject]@{ Action = 'RefreshAll'; TenantFilter = 'AllTenants' }
            }) -TriggerMetadata ([pscustomobject]@{ FunctionName = 'ExecCIPPDBCacheAdmin' })

        [int]$Response.StatusCode | Should -Be 404
        $Response.Body.Results | Should -Match 'No tenants'
    }

    It 'logs under AllTenants when RefreshAll fails without TenantFilter in the body' {
        Mock Start-CIPPDBCacheOrchestrator { throw 'Orchestrator unavailable' }

        $Response = Invoke-ExecCIPPDBCacheAdmin -Request ([pscustomobject]@{
                Headers = @{}
                Body    = [pscustomobject]@{ Action = 'RefreshAll' }
            }) -TriggerMetadata ([pscustomobject]@{ FunctionName = 'ExecCIPPDBCacheAdmin' })

        [int]$Response.StatusCode | Should -Be 500
        $script:LoggedTenant | Should -Be 'AllTenants'
    }
}
