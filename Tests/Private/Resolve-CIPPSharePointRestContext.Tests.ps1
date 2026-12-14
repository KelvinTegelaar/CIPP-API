# Pester tests for Resolve-CIPPSharePointRestContext

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Resolve-CIPPSharePointRestContext.ps1'

    function Get-SharePointAdminLink { param($Public, $tenantFilter, $SiteUrl) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/GraphHelper/Assert-CIPPSharePointHost.ps1')
    . $FunctionPath
}

Describe 'Resolve-CIPPSharePointRestContext' {
    BeforeEach {
        $script:SharePointInfo = [PSCustomObject]@{
            SharePointUrl = 'https://contoso.sharepoint.com'
            AdminUrl      = 'https://contoso-admin.sharepoint.com'
        }

        Mock -CommandName Get-SharePointAdminLink -MockWith { $script:SharePointInfo }
    }

    It 'builds scope, headers and site-scoped REST URIs from the admin link' {
        $Result = Resolve-CIPPSharePointRestContext -TenantFilter 'contoso.onmicrosoft.com' -SiteUrl 'https://contoso.sharepoint.com/sites/HR/'

        $Result.Scope | Should -Be 'https://contoso.sharepoint.com/.default'
        $Result.Headers.Accept | Should -Be 'application/json;odata=nometadata'
        $Result.SiteUrl | Should -Be 'https://contoso.sharepoint.com/sites/HR'
        $Result.BaseUri | Should -Be 'https://contoso.sharepoint.com/sites/HR/_api'
        $Result.WebUri | Should -Be 'https://contoso.sharepoint.com/sites/HR/_api/web'
        $Result.SharePointInfo | Should -Be $script:SharePointInfo
    }

    It 'accepts the SharePoint host <_>' -ForEach @(
        'https://contoso-my.sharepoint.com/personal/user_contoso_com'
        'https://contoso-admin.sharepoint.com'
        'https://CONTOSO.sharepoint.com/sites/HR'
        'https://contosoeur.sharepoint.com/sites/HR'
    ) {
        (Resolve-CIPPSharePointRestContext -TenantFilter 'contoso.onmicrosoft.com' -SiteUrl $_).BaseUri | Should -Be "$_/_api"
    }

    It 'refuses <_>' -ForEach @(
        'https://evil.example.com/sites/HR'
        'https://contoso.sharepoint.com.evil.example.com/sites/HR'
        'https://contoso.sharepoint.com@evil.example.com/sites/HR'
        'https://evil.example.com/contoso.sharepoint.com'
        'http://contoso.sharepoint.com/sites/HR'
        'contoso.sharepoint.com/sites/HR'
    ) {
        { Resolve-CIPPSharePointRestContext -TenantFilter 'contoso.onmicrosoft.com' -SiteUrl $_ } | Should -Throw '*is not a SharePoint URL*'
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'a query'; Url = 'https://contoso.sharepoint.com/sites/HR?x=' }
        @{ Name = 'a query after an api path'; Url = 'https://contoso.sharepoint.com/sites/HR/_api/web/lists?x=' }
        @{ Name = 'a query alias'; Url = 'https://contoso.sharepoint.com/sites/HR/_api/web/lists?@x=' }
        @{ Name = 'an encoded query'; Url = 'https://contoso.sharepoint.com/sites/HR%3Fx=' }
        @{ Name = 'a fragment'; Url = 'https://contoso.sharepoint.com/sites/HR#x' }
        @{ Name = 'an encoded fragment'; Url = 'https://contoso.sharepoint.com/sites/HR%23x' }
        @{ Name = 'a backslash'; Url = 'https://contoso.sharepoint.com/sites/HR\_api\web' }
        @{ Name = 'a backslash after a parent segment'; Url = 'https://contoso.sharepoint.com/sites/HR/x/..\_api/web' }
        @{ Name = 'an encoded backslash'; Url = 'https://contoso.sharepoint.com/sites/HR%5C_api/web' }
        @{ Name = 'a parent segment'; Url = 'https://contoso.sharepoint.com/sites/HR/../Finance' }
        @{ Name = 'a trailing parent segment'; Url = 'https://contoso.sharepoint.com/sites/HR/..' }
        @{ Name = 'a current segment'; Url = 'https://contoso.sharepoint.com/sites/HR/./Finance' }
        @{ Name = 'an encoded parent segment'; Url = 'https://contoso.sharepoint.com/sites/HR/%2e%2e/Finance' }
        @{ Name = 'a half encoded parent segment'; Url = 'https://contoso.sharepoint.com/sites/HR/.%2E/Finance' }
        @{ Name = 'an encoded current segment'; Url = 'https://contoso.sharepoint.com/sites/HR/%2e/Finance' }
        @{ Name = 'an api path'; Url = 'https://contoso.sharepoint.com/sites/HR/_api/web' }
        @{ Name = 'a trailing api segment'; Url = 'https://contoso.sharepoint.com/sites/HR/_api/' }
        @{ Name = 'an api path on the root site'; Url = 'https://contoso.sharepoint.com/_api/web' }
        @{ Name = 'an upper case api path'; Url = 'https://contoso.sharepoint.com/sites/HR/_API/web' }
        @{ Name = 'a mixed case api path'; Url = 'https://contoso.sharepoint.com/sites/HR/_Api/web' }
        @{ Name = 'an encoded api path'; Url = 'https://contoso.sharepoint.com/sites/HR/%5Fapi/web' }
        @{ Name = 'an api path with an encoded letter'; Url = 'https://contoso.sharepoint.com/sites/HR/_%61pi/web' }
        @{ Name = 'an api path behind an encoded slash'; Url = 'https://contoso.sharepoint.com/sites/HR%2F_api/web' }
        @{ Name = 'an api segment with a suffix'; Url = 'https://contoso.sharepoint.com/sites/HR/_api;x/web' }
        @{ Name = 'an api segment with an encoded tab'; Url = 'https://contoso.sharepoint.com/sites/HR/_api%09/web' }
        @{ Name = 'an api segment with a trailing dot'; Url = 'https://contoso.sharepoint.com/sites/HR/_api./web' }
        @{ Name = 'an api segment with an encoded space'; Url = 'https://contoso.sharepoint.com/sites/HR/_api%20/web' }
        @{ Name = 'a vti_bin path'; Url = 'https://contoso.sharepoint.com/sites/HR/_vti_bin/client.svc' }
        @{ Name = 'a vti_bin segment with a suffix'; Url = 'https://contoso.sharepoint.com/sites/HR/_vti_bin;x/client.svc' }
        @{ Name = 'an upper case vti_bin path'; Url = 'https://contoso.sharepoint.com/sites/HR/_VTI_BIN/client.svc' }
        @{ Name = 'an encoded vti_bin path'; Url = 'https://contoso.sharepoint.com/sites/HR/%5fvti%5Fbin/client.svc' }
    ) {
        $Thrown = $null
        try { Resolve-CIPPSharePointRestContext -TenantFilter 'contoso.onmicrosoft.com' -SiteUrl $Url } catch { $Thrown = $_ }

        $Thrown.Exception | Should -BeOfType ([System.ArgumentException])
        $Thrown.Exception.Message | Should -BeLike '*is not a site URL*'
        Should -Invoke Get-SharePointAdminLink -Times 0 -Exactly
    }

    It 'keeps <Name> as <Expected>' -ForEach @(
        @{ Name = 'the root site'; Url = 'https://contoso.sharepoint.com'; Expected = 'https://contoso.sharepoint.com' }
        @{ Name = 'the root site with a trailing slash'; Url = 'https://contoso.sharepoint.com/'; Expected = 'https://contoso.sharepoint.com' }
        @{ Name = 'a site'; Url = 'https://contoso.sharepoint.com/sites/HR'; Expected = 'https://contoso.sharepoint.com/sites/HR' }
        @{ Name = 'a site with a trailing slash'; Url = 'https://contoso.sharepoint.com/sites/HR/'; Expected = 'https://contoso.sharepoint.com/sites/HR' }
        @{ Name = 'a team site'; Url = 'https://contoso.sharepoint.com/teams/Project-X'; Expected = 'https://contoso.sharepoint.com/teams/Project-X' }
        @{ Name = 'a personal site'; Url = 'https://contoso-my.sharepoint.com/personal/first_last_contoso_com'; Expected = 'https://contoso-my.sharepoint.com/personal/first_last_contoso_com' }
        @{ Name = 'a personal site that starts with an underscore'; Url = 'https://contoso-my.sharepoint.com/personal/_svc_contoso_com'; Expected = 'https://contoso-my.sharepoint.com/personal/_svc_contoso_com' }
        @{ Name = 'a sub-site with an encoded space'; Url = 'https://contoso.sharepoint.com/sites/HR/Sub%20Web'; Expected = 'https://contoso.sharepoint.com/sites/HR/Sub%20Web' }
        @{ Name = 'a sub-site with a space'; Url = 'https://contoso.sharepoint.com/sites/HR/Sub Web'; Expected = 'https://contoso.sharepoint.com/sites/HR/Sub Web' }
        @{ Name = 'an encoded accented name'; Url = 'https://contoso.sharepoint.com/sites/Caf%C3%A9'; Expected = 'https://contoso.sharepoint.com/sites/Caf%C3%A9' }
        @{ Name = 'an accented name'; Url = "https://contoso.sharepoint.com/sites/Caf$([char]0xE9)"; Expected = "https://contoso.sharepoint.com/sites/Caf$([char]0xE9)" }
        @{ Name = 'an encoded percent sign'; Url = 'https://contoso.sharepoint.com/sites/100%25'; Expected = 'https://contoso.sharepoint.com/sites/100%25' }
        @{ Name = 'a mixed case host'; Url = 'https://CONTOSO.SharePoint.com/sites/HR'; Expected = 'https://CONTOSO.SharePoint.com/sites/HR' }
        @{ Name = 'a mixed case path'; Url = 'https://contoso.sharepoint.com/Sites/hr'; Expected = 'https://contoso.sharepoint.com/Sites/hr' }
        @{ Name = 'a dotted name'; Url = 'https://contoso.sharepoint.com/sites/v1.2'; Expected = 'https://contoso.sharepoint.com/sites/v1.2' }
        @{ Name = 'a name that ends in _api'; Url = 'https://contoso.sharepoint.com/sites/my_api'; Expected = 'https://contoso.sharepoint.com/sites/my_api' }
        @{ Name = 'a personal site whose name starts with _api'; Url = 'https://contoso-my.sharepoint.com/personal/_apiuser_contoso_com'; Expected = 'https://contoso-my.sharepoint.com/personal/_apiuser_contoso_com' }
        @{ Name = 'a personal site named _api'; Url = 'https://contoso-my.sharepoint.com/personal/_api_contoso_com'; Expected = 'https://contoso-my.sharepoint.com/personal/_api_contoso_com' }
        @{ Name = 'a personal site whose name starts with _api, with an encoded letter'; Url = 'https://contoso-my.sharepoint.com/personal/_api%75ser_contoso_com'; Expected = 'https://contoso-my.sharepoint.com/personal/_api%75ser_contoso_com' }
        @{ Name = 'a site whose name starts with _vti_bin'; Url = 'https://contoso.sharepoint.com/sites/_vti_binder'; Expected = 'https://contoso.sharepoint.com/sites/_vti_binder' }
        @{ Name = 'a site whose name starts with _vti_bin and a hyphen'; Url = 'https://contoso.sharepoint.com/sites/_vti_bin-archive'; Expected = 'https://contoso.sharepoint.com/sites/_vti_bin-archive' }
        @{ Name = 'a name that holds _vti_bin'; Url = 'https://contoso.sharepoint.com/sites/old_vti_bin_files'; Expected = 'https://contoso.sharepoint.com/sites/old_vti_bin_files' }
    ) {
        $Result = Resolve-CIPPSharePointRestContext -TenantFilter 'contoso.onmicrosoft.com' -SiteUrl $Url

        $Result.SiteUrl | Should -BeExactly $Expected
        $Result.BaseUri | Should -BeExactly "$Expected/_api"
        $Result.WebUri | Should -BeExactly "$Expected/_api/web"
        $Result.Scope | Should -BeExactly 'https://contoso.sharepoint.com/.default'
        $Result.Headers.Accept | Should -BeExactly 'application/json;odata=nometadata'
    }

    It 'looks the link up for the site, so a geo site gets its own scope' {
        Mock -CommandName Get-SharePointAdminLink -MockWith { [PSCustomObject]@{ SharePointUrl = 'https://contosoeur.sharepoint.com' } }

        $Result = Resolve-CIPPSharePointRestContext -TenantFilter 'contoso.onmicrosoft.com' -SiteUrl 'https://contosoeur.sharepoint.com/sites/HR/'

        $Result.Scope | Should -Be 'https://contosoeur.sharepoint.com/.default'
        Should -Invoke Get-SharePointAdminLink -Times 1 -Exactly -ParameterFilter {
            $Public -eq $false -and $tenantFilter -eq 'contoso.onmicrosoft.com' -and $SiteUrl -eq 'https://contosoeur.sharepoint.com/sites/HR'
        }
    }
}
