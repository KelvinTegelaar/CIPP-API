BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CIPPTable { param($TableName) @{ TableName = $TableName } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) $script:Stored }
    function Add-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) $script:Written.Add($Entity) }
    function Remove-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecGraphExplorerPreset.ps1').FullName

    $Principal = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"userDetails":"user@contoso.com"}'))
    function New-PresetRequest($Action) {
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ExecGraphExplorerPreset' }
            Headers = @{ 'x-ms-client-principal' = $Principal }
            Body    = [pscustomobject]@{ action = $Action; preset = [pscustomobject]@{ id = 'stored-id'; name = 'Users'; endpoint = 'users' } }
        }
    }
}

Describe 'Invoke-ExecGraphExplorerPreset' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Stored = [pscustomobject]@{ PartitionKey = 'Preset'; RowKey = 'stored-id'; Owner = 'user@contoso.com' }
    }

    It 'Copy writes the preset under a new id when the request names a stored one' {
        $Response = Invoke-ExecGraphExplorerPreset -Request (New-PresetRequest 'Copy')
        $Response.Body.Results[0].state | Should -Be 'success'
        $script:Written.Count | Should -Be 1
        $script:Written[0].RowKey | Should -Not -Be 'stored-id'
        $script:Written[0].RowKey -as [guid] | Should -Not -BeNullOrEmpty
        $script:Written[0].id | Should -Be $script:Written[0].RowKey
    }

    It 'An action sent as a list adds a preset under a new id' {
        $Request = New-PresetRequest 'Copy'
        $Request.Body.action = @('Copy', 'Save')
        $null = Invoke-ExecGraphExplorerPreset -Request $Request
        $script:Written.Count | Should -Be 1
        $script:Written[0].RowKey | Should -Not -Be 'stored-id'
    }

    It 'Save keeps the id of a preset the caller owns' {
        $null = Invoke-ExecGraphExplorerPreset -Request (New-PresetRequest 'Save')
        $script:Written[0].RowKey | Should -Be 'stored-id'
    }
}
