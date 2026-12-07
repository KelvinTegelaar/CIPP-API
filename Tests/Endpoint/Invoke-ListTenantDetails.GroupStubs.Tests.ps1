# ListTenantDetails lists the tenant's groups for the Edit Tenant page. A caller who can edit the tenant also gets,
# by name only, its groups outside the caller's scope that EditTenant lets them change.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListTenantDetails.ps1' -File)[0].FullName

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function New-GraphGetRequest { param($uri, $tenantid) }
    function Get-TenantProperties { param($customerId) }
    function Get-TenantGroups { param($TenantFilter, [switch]$SkipCache) }
    function Test-CIPPAccess { param($Request, [switch]$TenantList) }
    function Get-CippTenantGroupStub { param($CustomerId) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $LogData) }

    . $FunctionPath

    function script:Get-Details {
        Invoke-ListTenantDetails -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListTenantDetails' }; Headers = @{}; Query = [pscustomobject]@{ tenantFilter = 'a.example' } }) -TriggerMetadata $null
    }
}

Describe 'Invoke-ListTenantDetails groups' {
    BeforeEach {
        $script:EditableTenants = @('t-a')
        Mock Write-LogMessage { }
        Mock Get-TenantProperties { }
        Mock New-GraphGetRequest { [pscustomobject]@{ displayName = 'A'; id = 't-a' } }
        Mock Get-TenantGroups { [pscustomobject]@{ Id = 'g-held'; Name = 'Held'; Description = 'In scope'; GroupType = 'static' } }
        Mock Test-CIPPAccess { $script:EditableTenants }
        Mock Get-CippTenantGroupStub {
            [pscustomobject]@{ Id = 'g-held'; Name = 'Held'; GroupType = 'static' }
            [pscustomobject]@{ Id = 'g-ordinary'; Name = 'Ordinary'; GroupType = 'static' }
        }
    }

    It 'adds the tenant''s other changeable groups once each, for a caller who can edit the tenant' {
        $Response = Get-Details
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        @($Response.Body.Groups.Id) | Should -Be @('g-held', 'g-ordinary')
        Should -Invoke Get-CippTenantGroupStub -Times 1 -Exactly -ParameterFilter { $CustomerId -eq 't-a' }
        Should -Invoke Test-CIPPAccess -Times 1 -Exactly -ParameterFilter { $Request.Params.CIPPEndpoint -eq 'EditTenant' -and $TenantList }
    }

    It 'adds nothing for a caller who <Case>' -ForEach @(
        @{ Case = 'can edit other tenants only'; Editable = @('t-b') }
        @{ Case = 'can edit no tenant'; Editable = @() }
    ) {
        $script:EditableTenants = $Editable
        @((Get-Details).Body.Groups.Id) | Should -Be @('g-held')
        Should -Invoke Get-CippTenantGroupStub -Times 0 -Exactly
    }

    It 'adds nothing when the edit access check throws' {
        Mock Test-CIPPAccess { throw 'denied' }
        @((Get-Details).Body.Groups.Id) | Should -Be @('g-held')
    }

    It 'fails rather than list fewer groups when the changeable groups cannot be read' {
        Mock Get-CippTenantGroupStub { throw 'table unavailable' }
        (Get-Details).StatusCode | Should -Be ([System.Net.HttpStatusCode]::InternalServerError)
    }
}
