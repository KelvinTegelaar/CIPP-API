# Pester tests for the install command Invoke-ListApplicationQueue shows for a queued app.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { }
    function Select-CippAllowedTenantData { param([Parameter(ValueFromPipeline)]$InputObject, $TenantProperty) process { $InputObject } }

    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/Applications/Invoke-ListApplicationQueue.ps1')
}

Describe 'Invoke-ListApplicationQueue install command' {
    It 'shows the command of <Name>' -ForEach @(
        @{ Name = 'a row queued with its body'; Row = @{ tenant = 'north.example'; cmdLine = 'kept'; IntuneBody = @{ installCommandLine = 'built' } }; Expected = 'built' }
        @{ Name = 'an All Tenants row queued as fields'; Row = @{ tenant = 'AllTenants'; cmdLine = 'kept'; IntuneBody = $null }; Expected = 'kept' }
    ) {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ RowKey = 'row-1'; JSON = ($Row | ConvertTo-Json) } }

        (Invoke-ListApplicationQueue -Request @{}).Body[0].cmdLine | Should -BeExactly $Expected
    }
}
