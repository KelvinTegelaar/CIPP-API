# A new task is refused when the function its command resolves to is on the scheduler block list, however the
# request names that function. The real resolver runs here, so the name compared is the one it returns.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPScheduledTaskNextRun.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/Resolve-CIPPCommand.ps1')
    # Outside a request, as background callers run.
    function Get-CippRequestAllowedPermissions { }

    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force) }
    function Get-CIPPSchedulerBlockedCommands { }
    function Get-NormalizedError { param($Message) $Message }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant, $tenantid, $LogData) }
    $null = New-Module -Name CIPPCore -ScriptBlock {
        function Get-GraphToken { param($TenantFilter) }
        function Clear-CIPPImmutableID { param($TenantFilter) }
    } | Import-Module -Force -PassThru

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Add-CIPPScheduledTask.ps1')

    function New-Task {
        param([string]$Command)
        [pscustomobject]@{
            Name          = 'New task'
            Command       = @{ value = $Command }
            TenantFilter  = 'a.onmicrosoft.com'
            Parameters    = [pscustomobject]@{}
            ScheduledTime = [string][int64]([DateTimeOffset]::UtcNow.AddDays(30).ToUnixTimeSeconds())
        }
    }
}

AfterAll {
    Remove-Module -Name CIPPCore -Force -ErrorAction SilentlyContinue
}

Describe 'Add-CIPPScheduledTask block list' {
    BeforeEach {
        $script:CapturedEntity = $null
        Mock Get-CIPPTable { @{ Context = 'stub' } }
        Mock Get-CIPPAzDataTableEntity { $null }
        Mock Add-CIPPAzDataTableEntity { $script:CapturedEntity = $Entity }
        Mock Get-CIPPSchedulerBlockedCommands { @('Get-GraphToken') }
        Mock Write-LogMessage {}
    }

    It 'refuses the command "<Requested>", which resolves to a function on the list' -ForEach @(
        @{ Requested = 'Get-GraphToken' }
        @{ Requested = '\Get-GraphToken' }
        @{ Requested = '.\Get-GraphToken' }
    ) {
        $Result = Add-CIPPScheduledTask -Task (New-Task -Command $Requested)

        $Result | Should -Be "Error - The command '$Requested' is not permitted to run as a scheduled task."
        $script:CapturedEntity | Should -BeNullOrEmpty
    }

    It 'still stores a command that is not on the list' {
        $null = Add-CIPPScheduledTask -Task (New-Task -Command 'Clear-CIPPImmutableID')

        $script:CapturedEntity.Command | Should -Be 'Clear-CIPPImmutableID'
    }
}
