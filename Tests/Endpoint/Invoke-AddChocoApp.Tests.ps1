# Pester tests for the Chocolatey install command Invoke-AddChocoApp queues for each tenant.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:PreviousRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    function Resolve-CippBulkSelectedTenant { param($Request, $SelectedTenants) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text) }
    function Get-CippTable { param($tablename) @{} }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Tools/ConvertTo-CIPPScriptBlockValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPSafePwshArg.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/Applications/Invoke-AddChocoApp.ps1')
}

AfterAll {
    $env:CIPPRootPath = $script:PreviousRootPath
}

Describe 'Invoke-AddChocoApp install command' {
    BeforeEach {
        $script:Queued = @{}
        Mock Write-LogMessage { }
        Mock Resolve-CippBulkSelectedTenant { [pscustomobject]@{ defaultDomainName = 'north.example' }, [pscustomobject]@{ defaultDomainName = 'obrien.example' } }
        Mock Get-CIPPTextReplacement { $Text.Replace('%site%', $(if ($TenantFilter -eq 'obrien.example') { "O'Brien" } else { 'north' })) }
        Mock Add-CIPPAzDataTableEntity { $Row = $Entity.JSON | ConvertFrom-Json; $script:Queued[$Row.tenant] = $Row.IntuneBody.installCommandLine }
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'AddChocoApp' }
            Headers = @{}
            Body    = [pscustomobject]@{ PackageName = 'git'; ApplicationName = 'Git'; CustomRepo = 'https://repo.example/%site%'; customArguments = '--params %site%' }
        }
        $null = Invoke-AddChocoApp -Request $Request
    }

    It 'quotes a variable value that holds an apostrophe as one argument' {
        $script:Queued['obrien.example'] | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomRepo 'https://repo.example/O''Brien' -CustomArguments '--params O''Brien'"
    }

    It 'keeps the command for a variable value without an apostrophe' {
        $script:Queued['north.example'] | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomRepo 'https://repo.example/north' -CustomArguments '--params north'"
    }

    It 'queues an All Tenants deployment as fields for the upload to build per tenant' {
        Mock Resolve-CippBulkSelectedTenant { [pscustomobject]@{ defaultDomainName = 'AllTenants' } }
        Mock Add-CIPPAzDataTableEntity { $script:Row = $Entity.JSON | ConvertFrom-Json }
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'AddChocoApp' }
            Headers = @{}
            Body    = [pscustomobject]@{ PackageName = 'git'; ApplicationName = 'Git'; CustomRepo = 'https://repo.example/%site%'; customArguments = '--params %site%' }
        }
        $null = Invoke-AddChocoApp -Request $Request

        $script:Row.IntuneBody | Should -BeNullOrEmpty
        $script:Row.cmdLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomRepo 'https://repo.example/north' -CustomArguments '--params north'"
        $script:Row.PackageName | Should -BeExactly 'git'
        $script:Row.CustomRepo | Should -BeExactly 'https://repo.example/%site%'
        $script:Row.customArguments | Should -BeExactly '--params %site%'
    }

    It 'refuses a package name that holds a variable' {
        $script:Queued = @{}
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'AddChocoApp' }
            Headers = @{}
            Body    = [pscustomobject]@{ PackageName = 'git%site%'; ApplicationName = 'Git' }
        }
        $Response = Invoke-AddChocoApp -Request $Request

        $Response.StatusCode | Should -Be 400
        $script:Queued.Count | Should -Be 0
    }
}
