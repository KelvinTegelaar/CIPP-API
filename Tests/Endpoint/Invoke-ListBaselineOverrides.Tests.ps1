BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $BackendRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') -ErrorAction SilentlyContinue
    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) [pscustomobject]@{ customerId = 'tenant-id'; defaultDomainName = 'contoso.com'; initialDomainName = 'contoso.onmicrosoft.com' } }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($TableName, $Filter) }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippErrorStatusCode { param($ErrorRecord) 500 }
    . (Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Standards/Invoke-ListBaselineOverrides.ps1')

    function New-Override($ScopeId, $Standard, $Variables) {
        [pscustomobject]@{
            RowKey = "tenant_$ScopeId-$Standard-adhoc"; standardName = $Standard; scopeId = $ScopeId
            expectedValue = $Variables; remediateEnabled = $true; alertEnabled = $false; alertOnRemediate = $false
            reason = 'agreed with the client'; expires = '1800000000'; updatedBy = 'tester@example.com'; updatedAt = 1796400000
        }
    }
}

Describe 'Invoke-ListBaselineOverrides' {
    BeforeEach {
        $script:Request = [pscustomobject]@{ Headers = @{}; Query = [pscustomobject]@{ tenantFilter = 'contoso.com'; standard = $null } }
    }

    It 'returns the stored configuration of this tenant''s overrides only' {
        Mock Get-CIPPAzDataTableEntity {
            New-Override 'tenant-id' 'GuestInvite' '{"allowInvitesFrom":"adminsAndGuestInviters"}'
            New-Override 'contoso.onmicrosoft.com' 'DisableTenantCreation' ''
            New-Override 'other-tenant' 'GuestInvite' '{"allowInvitesFrom":"everyone"}'
        }
        $Response = Invoke-ListBaselineOverrides -Request $Request
        $Response.StatusCode | Should -Be 200
        $Response.Body.Count | Should -Be 2
        $Response.Body[0].variables.allowInvitesFrom | Should -Be 'adminsAndGuestInviters'
        $Response.Body[0].remediateEnabled | Should -BeTrue
        $Response.Body[0].alertEnabled | Should -BeFalse
        $Response.Body[0].expires | Should -Be '1800000000'
        $Response.Body[1].standardName | Should -Be 'DisableTenantCreation'
    }

    It 'limits the read to one standard' {
        Mock Get-CIPPAzDataTableEntity { }
        $Request.Query.standard = 'GuestInvite'
        $Response = Invoke-ListBaselineOverrides -Request $Request
        $Response.StatusCode | Should -Be 200
        @($Response.Body).Count | Should -Be 0
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Filter -like "*standardName eq 'GuestInvite'" }
    }

    It 'answers 400 without a tenant' {
        $Request.Query.tenantFilter = $null
        (Invoke-ListBaselineOverrides -Request $Request).StatusCode | Should -Be 400
    }

    It 'answers an error when the overrides cannot be read' {
        Mock Get-CIPPAzDataTableEntity { Write-Error 'The table is unavailable' }
        $Response = Invoke-ListBaselineOverrides -Request $Request
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike 'Failed to list tenant overrides*'
    }
}
