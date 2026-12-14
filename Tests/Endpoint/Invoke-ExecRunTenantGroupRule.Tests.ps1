BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecRunTenantGroupRule.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName

    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Test-CippAccess { param($Request, [switch]$GroupList) 'AllGroups' }
    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) $script:Group }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }
    function Start-TenantDynamicGroupOrchestrator { param([string[]]$GroupId, [string]$TenantFilter) }
    function Write-LogMessage { param($API, $tenant, $headers, $message, $Sev) }
    function Get-NormalizedError { param($Message) $Message }

    . $FunctionPath
}

Describe 'Invoke-ExecRunTenantGroupRule' {
    BeforeEach {
        $script:Group = [pscustomobject]@{ RowKey = 'g1'; Name = 'One' }
        Mock Start-TenantDynamicGroupOrchestrator {}
    }

    It 'queues the one group' {
        $Response = Invoke-ExecRunTenantGroupRule -Request ([pscustomobject]@{ Headers = @{}; Query = @{}; Body = @{ groupId = 'g1' } })

        $Response.StatusCode | Should -Be 200
        Should -Invoke Start-TenantDynamicGroupOrchestrator -Times 1 -Exactly -ParameterFilter { ($GroupId -join ',') -eq 'g1' }
    }

    It 'refuses <Label> group id instead of running every group' -ForEach @(
        @{ Label = 'a missing'; Body = @{} }
        @{ Label = 'an empty'; Body = @{ groupId = '' } }
    ) {
        $Response = Invoke-ExecRunTenantGroupRule -Request ([pscustomobject]@{ Headers = @{}; Query = @{}; Body = $Body })

        $Response.StatusCode | Should -Be 400
        Should -Invoke Start-TenantDynamicGroupOrchestrator -Times 0 -Exactly
    }

    It 'returns 404 and queues nothing for a group that does not exist' {
        $script:Group = $null

        $Response = Invoke-ExecRunTenantGroupRule -Request ([pscustomobject]@{ Headers = @{}; Query = @{}; Body = @{ groupId = 'gone' } })

        $Response.StatusCode | Should -Be 404
        Should -Invoke Start-TenantDynamicGroupOrchestrator -Times 0 -Exactly
    }

    It 'returns 500 when the run cannot be queued' {
        Mock Start-TenantDynamicGroupOrchestrator { throw 'queue down' }

        $Response = Invoke-ExecRunTenantGroupRule -Request ([pscustomobject]@{ Headers = @{}; Query = @{}; Body = @{ groupId = 'g1' } })

        $Response.StatusCode | Should -Be 500
    }
}
