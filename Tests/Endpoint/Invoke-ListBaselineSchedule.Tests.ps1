BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($TableName, $Filter, $Property) }
    . (Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Standards/Invoke-ListBaselineSchedule.ps1')

    $script:BaselineTimerId = (Get-Content -Raw (Join-Path $BackendRoot 'Config/CIPPTimers.json') | ConvertFrom-Json |
            Where-Object Command -EQ 'Start-CIPPBaselineOrchestrator').Id
}

Describe 'Invoke-ListBaselineSchedule' {
    It 'returns the next and last start of the baseline timer' {
        $Next = [DateTimeOffset]::new(2026, 12, 9, 0, 7, 57, [TimeSpan]::Zero)
        $Last = [DateTimeOffset]::new(2026, 12, 8, 12, 8, 15, [TimeSpan]::Zero)
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ NextFire = $Next; LastFired = $Last } }

        $Response = Invoke-ListBaselineSchedule -Request @{}
        $Response.StatusCode | Should -Be 200
        $Response.Body.NextRun | Should -Be $Next
        $Response.Body.LastRun | Should -Be $Last
    }

    It 'point-reads the row of the timer that CIPPTimers.json defines' {
        $BaselineTimerId | Should -Not -BeNullOrEmpty
        Mock Get-CIPPAzDataTableEntity { }
        $null = Invoke-ListBaselineSchedule -Request @{}
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            $Filter -eq "PartitionKey eq 'Timer' and RowKey eq '$BaselineTimerId'" -and
            $Property -contains 'PartitionKey' -and $Property -contains 'RowKey'
        }
    }

    It 'answers 200 with empty times when the row has no next start (Function App installs)' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ NextOccurrence = [DateTimeOffset]::UtcNow } }
        $Response = Invoke-ListBaselineSchedule -Request @{}
        $Response.StatusCode | Should -Be 200
        $Response.Body.NextRun | Should -BeNullOrEmpty
        $Response.Body.LastRun | Should -BeNullOrEmpty
    }

    It 'answers 500 when the table read fails' {
        # The table helper reports storage failures with Write-Error, not a throw.
        Mock Get-CIPPAzDataTableEntity { Write-Error 'table offline' }
        $Response = Invoke-ListBaselineSchedule -Request @{}
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*table offline*'
    }
}
