# Pester tests for the row Invoke-AddMSPApp queues for each tenant.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:PreviousRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    function Resolve-CippBulkSelectedTenant { param($Request, $SelectedTenants) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text) $Text }
    function Get-CippTable { param($tablename) @{} }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/ConvertTo-CIPPScriptBlockValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPSafePwshArg.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPMSPAppInstallCommand.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/Applications/Invoke-AddMSPApp.ps1')

    function Get-QueuedRow {
        param($Tenant, $Token)
        Mock Resolve-CippBulkSelectedTenant { $Tenant }.GetNewClosure()
        Mock Add-CIPPAzDataTableEntity { $script:Row = $Entity.JSON | ConvertFrom-Json }
        Mock Write-LogMessage { }
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'AddMSPApp' }
            Headers = @{}
            Body    = [pscustomobject]@{ DisplayName = 'Ninja'; RMMName = [pscustomobject]@{ value = 'ninja' }; params = [pscustomobject]@{ NinjaToken = $Token } }
        }
        $null = Invoke-AddMSPApp -Request $Request
        $script:Row
    }
}

AfterAll {
    $env:CIPPRootPath = $script:PreviousRootPath
}

Describe 'Invoke-AddMSPApp queue row' {
    It 'queues the built body for a tenant' {
        $Row = Get-QueuedRow -Tenant ([pscustomobject]@{ customerId = 'cust-1'; defaultDomainName = 'north.example' }) -Token ([pscustomobject]@{ 'cust-1' = 'tok-north' })

        $Row.IntuneBody.installCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Token 'tok-north'"
        $Row.params | Should -BeNullOrEmpty
    }

    It 'queues an All Tenants deployment as fields for the upload to build per tenant' {
        $Row = Get-QueuedRow -Tenant ([pscustomobject]@{ customerId = 'AllTenants'; defaultDomainName = 'AllTenants' }) -Token ([pscustomobject]@{ AllTenants = 'tok-%site%' })

        $Row.IntuneBody | Should -BeNullOrEmpty
        $Row.params.NinjaToken.AllTenants | Should -BeExactly 'tok-%site%'
        $Row.cmdLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Token 'tok-%site%'"
        $Row.MSPAppName | Should -BeExactly 'ninja'
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -eq 'MSP Application Ninja added to queue' }
    }
}
