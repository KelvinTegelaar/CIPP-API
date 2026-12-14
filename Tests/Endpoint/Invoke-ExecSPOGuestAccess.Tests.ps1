# Pester tests for Invoke-ExecSPOGuestAccess

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Write-LogMessage { param($Headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = $Exception.Exception.Message } }
    function Test-CIPPSharePointGuestUser { param($User) $true }

    foreach ($Helper in 'GraphHelper/Get-SharePointAdminLink', 'GraphHelper/Assert-CIPPSharePointHost', 'Resolve-CIPPSharePointRestContext', 'Get-CippErrorStatusCode') {
        . (Join-Path $RepoRoot "Modules/CIPPCore/Public/$Helper.ps1")
    }
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Teams-Sharepoint/Invoke-ExecSPOGuestAccess.ps1')

    function Invoke-Expire {
        param($SiteUrl)
        Invoke-ExecSPOGuestAccess -Request ([PSCustomObject]@{
                Params  = @{ CIPPEndpoint = 'ExecSPOGuestAccess' }
                Headers = @{}
                Body    = [PSCustomObject]@{ tenantFilter = 'contoso.onmicrosoft.com'; SiteUrl = $SiteUrl; SiteUserId = 5; Action = 'Expire' }
            })
    }
}

Describe 'Invoke-ExecSPOGuestAccess' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        function global:New-GraphGetRequest {
            param($uri, $tenantid, $scope, $AsApp, $extraHeaders, [switch]$UseCertificate)
            if ($uri -eq 'https://graph.microsoft.com/beta/sites/root') {
                return [PSCustomObject]@{ siteCollection = @{ hostname = 'contoso.sharepoint.com' } }
            }
            $script:Calls.Add([PSCustomObject]@{ Uri = $uri; Scope = $scope })
            [PSCustomObject]@{ Id = 5; Title = 'Guest'; Email = 'guest@example.com' }
        }
        function global:New-GraphPostRequest {
            param($uri, $tenantid, $scope, $type, $body, $contentType, $AddedHeaders, [switch]$UseCertificate, $AsApp)
            $script:Calls.Add([PSCustomObject]@{ Uri = $uri; Scope = $scope })
        }
    }

    AfterAll {
        Remove-Item -Path Function:\New-GraphGetRequest, Function:\New-GraphPostRequest -ErrorAction SilentlyContinue
    }

    It 'expires the guest on <SiteUrl> with the scope <Scope>' -ForEach @(
        @{ SiteUrl = 'https://contoso.sharepoint.com/sites/HR'; Scope = 'https://contoso.sharepoint.com/.default' }
        @{ SiteUrl = 'https://contoso.sharepoint.com/sites/HR/'; Scope = 'https://contoso.sharepoint.com/.default' }
        @{ SiteUrl = 'https://contoso-my.sharepoint.com/personal/first_last_contoso_com'; Scope = 'https://contoso.sharepoint.com/.default' }
        @{ SiteUrl = 'https://contosoeur.sharepoint.com/sites/HR'; Scope = 'https://contosoeur.sharepoint.com/.default' }
    ) {
        $Response = Invoke-Expire -SiteUrl $SiteUrl

        $Site = $SiteUrl.TrimEnd('/')
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $script:Calls.Uri | Should -BeExactly @(
            "$Site/_api/web/SiteUsers/GetById(@a)?@a=5&`$select=Id,Title,Email,LoginName,Expiration,IsShareByEmailGuestUser,IsEmailAuthenticationGuestUser"
            "$Site/_api/web/SiteUsers/GetById(@a)/Expire?@a=5"
        )
        $script:Calls.Scope | Should -BeExactly @($Scope, $Scope)
    }
}
