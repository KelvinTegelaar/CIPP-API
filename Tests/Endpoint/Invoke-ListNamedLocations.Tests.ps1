# Named location usage: isUsed and usedByPolicies come from the Conditional Access policies,
# in both the live read and the cached AllTenants read.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    if (-not ('CIPP.CippJson' -as [type])) { Add-Type -Path (Join-Path $BackendRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') }

    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$ByTenant) }
    function New-GraphBulkRequest { param($Requests, $tenantid, $asapp) }
    function Get-NormalizedError { param($Message) $Message }

    . (Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Conditional/Invoke-ListNamedLocations.ps1')

    function New-Request([string]$Tenant) {
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListNamedLocations' }; Headers = @{}; Query = [pscustomobject]@{ TenantFilter = $Tenant } }
    }
    function New-Policy([string]$Name, $Include, $Exclude) {
        @{ displayName = $Name; conditions = @{ locations = @{ includeLocations = @($Include); excludeLocations = @($Exclude) } } }
    }
    function New-CacheRow($Item) { [pscustomobject]@{ Data = ($Item | ConvertTo-Json -Depth 10 -Compress); Timestamp = (Get-Date) } }

    $script:Locations = @(
        [pscustomobject]@{ id = 'loc-included'; displayName = 'Included'; countriesAndRegions = @('DK') }
        [pscustomobject]@{ id = 'loc-excluded'; displayName = 'Excluded'; ipRanges = @(@{ cidrAddress = '1.1.1.1/32' }) }
        [pscustomobject]@{ id = 'loc-unused'; displayName = 'Unused'; countriesAndRegions = @('SE') }
    )
    $script:Policies = @(
        (New-Policy 'Policy A' @('loc-included', 'All') @()),
        (New-Policy 'Policy B' @('AllTrusted') @('loc-excluded', 'loc-included'))
    )
}

Describe 'Invoke-ListNamedLocations usage' {
    Context 'live single tenant read' {
        BeforeEach {
            Mock -CommandName New-GraphBulkRequest -MockWith {
                @(
                    [pscustomobject]@{ id = 'namedLocations'; status = 200; body = [pscustomobject]@{ value = $script:Locations } }
                    [pscustomobject]@{ id = 'policies'; status = 200; body = [pscustomobject]@{ value = ($script:Policies | ForEach-Object { [pscustomobject]$_ | ConvertTo-Json -Depth 10 | ConvertFrom-Json }) } }
                )
            }
            $script:Rows = (Invoke-ListNamedLocations -Request (New-Request 'contoso.com') -TriggerMetadata $null).Body
        }
        It 'marks a location used by include and lists the policies' {
            $Row = $script:Rows | Where-Object id -eq 'loc-included'
            $Row.isUsed | Should -BeTrue
            $Row.usedByPolicies | Should -Be 'Policy A, Policy B'
        }
        It 'marks a location used by exclude' {
            $Row = $script:Rows | Where-Object id -eq 'loc-excluded'
            $Row.isUsed | Should -BeTrue
            $Row.usedByPolicies | Should -Be 'Policy B'
        }
        It 'marks an unreferenced location unused' {
            $Row = $script:Rows | Where-Object id -eq 'loc-unused'
            $Row.isUsed | Should -BeFalse
            $Row.usedByPolicies | Should -Be ''
        }
        It 'does not count All or AllTrusted as a location' {
            @($script:Rows | Where-Object isUsed).Count | Should -Be 2
        }
        It 'returns 500 when paging of the policies was incomplete' {
            Mock -CommandName New-GraphBulkRequest -MockWith {
                @(
                    [pscustomobject]@{ id = 'namedLocations'; status = 200; body = [pscustomobject]@{ value = $script:Locations } }
                    [pscustomobject]@{ id = 'policies'; status = 200; PagingIncomplete = $true; PagingError = 'page lost'; body = [pscustomobject]@{ value = @() } }
                )
            }
            (Invoke-ListNamedLocations -Request (New-Request 'contoso.com') -TriggerMetadata $null).StatusCode | Should -Be 500
        }
        It 'returns 500 when the policies read fails' {
            Mock -CommandName New-GraphBulkRequest -MockWith {
                @(
                    [pscustomobject]@{ id = 'namedLocations'; status = 200; body = [pscustomobject]@{ value = $script:Locations } }
                    [pscustomobject]@{ id = 'policies'; status = 403; body = [pscustomobject]@{ error = [pscustomobject]@{ message = 'denied' } } }
                )
            }
            (Invoke-ListNamedLocations -Request (New-Request 'contoso.com') -TriggerMetadata $null).StatusCode | Should -Be 500
        }
    }

    Context 'AllTenants cached read' {
        BeforeEach {
            Mock -CommandName Get-CIPPDbItem -MockWith {
                if ($Type -eq 'NamedLocations') {
                    [ordered]@{ 'a.com' = @($script:Locations | ForEach-Object { New-CacheRow $_ }); 'b.com' = @(New-CacheRow $script:Locations[0]) }
                } else {
                    [ordered]@{ 'a.com' = @($script:Policies | ForEach-Object { New-CacheRow $_ }) }
                }
            }
            $script:Rows = (Invoke-ListNamedLocations -Request (New-Request 'AllTenants') -TriggerMetadata $null).Body
        }
        It 'computes usage per tenant from the cached policies' {
            $A = @($script:Rows | Where-Object Tenant -eq 'a.com')
            ($A | Where-Object id -eq 'loc-included').usedByPolicies | Should -Be 'Policy A, Policy B'
            ($A | Where-Object id -eq 'loc-excluded').isUsed | Should -BeTrue
            ($A | Where-Object id -eq 'loc-unused').isUsed | Should -BeFalse
        }
        It 'does not borrow another tenant policies' {
            ($script:Rows | Where-Object Tenant -eq 'b.com').isUsed | Should -BeFalse
        }
        It 'does not count All or AllTrusted as a location' {
            @($script:Rows | Where-Object { $_.Tenant -eq 'a.com' -and $_.isUsed }).Count | Should -Be 2
        }
    }
}
