# ListGraphRequest with no tenant reads the partner tenant, so only a caller with every tenant may leave it out.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListGraphRequest.ps1' -File)[0].FullName

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
        [object]$Headers
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Test-CIPPAccess { param($Request, [switch]$TenantList) }
    function Get-GraphRequestList { param($TenantFilter, [Parameter(ValueFromRemainingArguments)]$Rest) }
    function Get-CippGraphEndpointLabel { param($Endpoint) $Endpoint }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $LogData) }

    . $FunctionPath

    function script:Invoke-Proxy {
        param($TenantFilter)
        $Query = [pscustomobject]@{ Endpoint = 'tenantRelationships/managedTenants/tenants' }
        if ($TenantFilter) { $Query | Add-Member -NotePropertyName TenantFilter -NotePropertyValue $TenantFilter }
        Invoke-ListGraphRequest -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListGraphRequest' }; Headers = @{}; Query = $Query }) -TriggerMetadata ([pscustomobject]@{ Headers = @{ Referer = 'https://cipp.example/tools/graph-explorer' } })
    }
}

Describe 'Invoke-ListGraphRequest without a tenant' {
    BeforeEach {
        Mock Write-LogMessage { }
        Mock Get-GraphRequestList { [pscustomobject]@{ Results = @(); Metadata = $null } }
    }

    It 'answers 403 for a caller limited to <Name> and makes no request' -ForEach @(
        @{ Name = 'one tenant'; Allowed = @('11111111-1111-1111-1111-111111111111') }
        @{ Name = 'no tenants'; Allowed = @() }
    ) {
        Mock Test-CIPPAccess { , $Allowed }
        $Response = Invoke-Proxy
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::Forbidden)
        Should -Invoke Get-GraphRequestList -Times 0 -Exactly
    }

    It 'still runs for a caller with every tenant' {
        Mock Test-CIPPAccess { 'AllTenants' }
        $Response = Invoke-Proxy
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Get-GraphRequestList -Times 1 -Exactly
    }

    It 'does not ask for the tenant list when a tenant is named' {
        Mock Test-CIPPAccess { , @('11111111-1111-1111-1111-111111111111') }
        $Response = Invoke-Proxy -TenantFilter 'contoso.com'
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke Test-CIPPAccess -Times 0 -Exactly
        Should -Invoke Get-GraphRequestList -Times 1 -Exactly -ParameterFilter { $TenantFilter -eq 'contoso.com' }
    }
}
