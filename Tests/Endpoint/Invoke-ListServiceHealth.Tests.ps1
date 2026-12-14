# ListServiceHealth AllTenants sends one request per tenant in a concurrent batch and tags each issue with its tenant.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListServiceHealth.ps1' -File)[0].FullName

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
        [object]$Headers
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-Tenants { }
    function New-GraphMultiTenantBulkRequest { param($TenantRequests, $AsApp) }
    function New-GraphGetRequest { param($uri, $tenantid) }

    . $FunctionPath
}

Describe 'Invoke-ListServiceHealth AllTenants' {
    It 'tags each tenant''s issues with that tenant and leaves out a tenant that failed' {
        Mock -CommandName Get-Tenants -MockWith {
            [PSCustomObject]@{ displayName = 'Alpha'; defaultDomainName = 'a.com' }
            [PSCustomObject]@{ displayName = 'Beta'; defaultDomainName = 'b.com' }
            [PSCustomObject]@{ displayName = 'Gamma'; defaultDomainName = 'c.com' }
        }
        Mock -CommandName New-GraphMultiTenantBulkRequest -MockWith {
            [PSCustomObject]@{ TenantFilter = 'a.com'; Error = $null; Responses = @([PSCustomObject]@{ status = 200; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ ID = 'EX1'; service = 'Exchange'; feature = 'Mail'; impactDescription = 'slow' }) } }) }
            [PSCustomObject]@{ TenantFilter = 'b.com'; Error = $null; Responses = @([PSCustomObject]@{ status = 403; body = [PSCustomObject]@{ error = [PSCustomObject]@{ message = 'Forbidden' } } }) }
            [PSCustomObject]@{ TenantFilter = 'c.com'; Error = $null; Responses = @([PSCustomObject]@{ status = 200; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ ID = 'TM2'; service = 'Teams' }, [PSCustomObject]@{ ID = 'SP3'; service = 'SharePoint' }) } }) }
        }

        $Response = Invoke-ListServiceHealth -Request ([PSCustomObject]@{ Query = [PSCustomObject]@{ tenantFilter = 'AllTenants' } }) -TriggerMetadata $null

        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        $Response.Body.issueId | Should -Be @('EX1', 'TM2', 'SP3')
        $Response.Body.TenantName | Should -Be @('Alpha', 'Gamma', 'Gamma')
        $Response.Body.DefaultDomainName | Should -Be @('a.com', 'c.com', 'c.com')
        $Response.Body[0].desc | Should -Be 'slow'
        Should -Invoke New-GraphMultiTenantBulkRequest -Times 1 -ParameterFilter { $AsApp -eq $false -and @($TenantRequests).Count -eq 3 }
    }
}
