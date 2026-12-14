# Pester tests for Invoke-ExecDeleteRecycleBinItems

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $ExecPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Teams-Sharepoint/Invoke-ExecDeleteRecycleBinItems.ps1'

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Resolve-CIPPSharePointRestContext {
        param($TenantFilter, $SiteUrl)
        [PSCustomObject]@{
            Scope   = 'https://contoso.sharepoint.com/.default'
            Headers = @{ Accept = 'application/json;odata=nometadata' }
            BaseUri = 'https://contoso.sharepoint.com/sites/a/_api'
        }
    }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')

    . $ExecPath

    function Invoke-Delete {
        param($Body)
        Invoke-ExecDeleteRecycleBinItems -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'ExecDeleteRecycleBinItems' }
                Headers = @{}
                Body    = [pscustomobject]$Body
            })
    }
}

Describe 'Invoke-ExecDeleteRecycleBinItems' {
    BeforeEach {
        $script:PostCalls = [System.Collections.Generic.List[object]]::new()
        $script:PostThrows = $false
        function global:New-GraphPostRequest {
            param($uri, $tenantid, $scope, $type, $body, $contentType, $AddedHeaders, [switch]$UseCertificate, $AsApp)
            if ($script:PostThrows) { throw 'Access denied' }
            $script:PostCalls.Add([pscustomobject]@{ Uri = $uri; Body = $body })
        }
    }

    It 'returns BadRequest when SiteUrl is missing' {
        $Response = Invoke-Delete @{ tenantFilter = 'contoso.onmicrosoft.com'; Ids = @('a') }
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        $script:PostCalls.Count | Should -Be 0
    }

    It 'returns BadRequest when no ids are selected' {
        $Response = Invoke-Delete @{ tenantFilter = 'contoso.onmicrosoft.com'; SiteUrl = 'https://contoso.sharepoint.com/sites/a'; Ids = @() }
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        $script:PostCalls.Count | Should -Be 0
    }

    It 'returns BadRequest for an id that is not a GUID' {
        $Response = Invoke-Delete @{ tenantFilter = 'contoso.onmicrosoft.com'; SiteUrl = 'https://contoso.sharepoint.com/sites/a'; Ids = @('11111111-1111-1111-1111-111111111111', ' ') }
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        $script:PostCalls.Count | Should -Be 0
    }

    It 'posts the selected ids to DeleteByIds and reports a count, not names' {
        $Response = Invoke-Delete @{ tenantFilter = 'contoso.onmicrosoft.com'; SiteUrl = 'https://contoso.sharepoint.com/sites/a'; Ids = '11111111-1111-1111-1111-111111111111'; ItemNames = 'report.docx' }
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $script:PostCalls.Count | Should -Be 1
        $script:PostCalls[0].Uri | Should -Be 'https://contoso.sharepoint.com/sites/a/_api/site/RecycleBin/DeleteByIds'
        (ConvertFrom-Json $script:PostCalls[0].Body).ids | Should -Be @('11111111-1111-1111-1111-111111111111')
        $Response.Body.Results | Should -BeLike 'Permanently deleted 1 item(s)*'
        $Response.Body.Results | Should -Not -BeLike '*report.docx*'
    }

    It 'returns InternalServerError when SharePoint refuses' {
        $script:PostThrows = $true
        $Response = Invoke-Delete @{ tenantFilter = 'contoso.onmicrosoft.com'; SiteUrl = 'https://contoso.sharepoint.com/sites/a'; Ids = @('11111111-1111-1111-1111-111111111111') }
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::InternalServerError)
        $Response.Body.Results | Should -BeLike '*Access denied*'
    }
}
