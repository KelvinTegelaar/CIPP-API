# Pester tests for Resolve-CIPPSharePointLibraryRootUri

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    foreach ($Helper in 'GraphHelper/Get-SharePointAdminLink', 'GraphHelper/Assert-CIPPSharePointHost', 'Resolve-CIPPSharePointRestContext', 'Resolve-CIPPSharePointLibraryRootUri') {
        . (Join-Path $RepoRoot "Modules/CIPPCore/Public/$Helper.ps1")
    }
}

Describe 'Resolve-CIPPSharePointLibraryRootUri' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        function global:New-GraphGetRequest {
            param($uri, $tenantid, $scope, $AsApp, $extraHeaders, [switch]$UseCertificate)
            if ($uri -eq 'https://graph.microsoft.com/beta/sites/root') {
                return [PSCustomObject]@{ siteCollection = @{ hostname = 'contoso.sharepoint.com' } }
            }
            $script:Calls.Add([PSCustomObject]@{ Uri = $uri; Scope = $scope })
            [PSCustomObject]@{ RootFolder = @{ ServerRelativeUrl = '/sites/HR/Shared Documents' } }
        }
    }

    AfterAll {
        Remove-Item -Path Function:\New-GraphGetRequest -ErrorAction SilentlyContinue
    }

    It 'reads the library root of <SiteUrl> with the scope <Scope>' -ForEach @(
        @{ SiteUrl = 'https://contoso.sharepoint.com/sites/HR'; Scope = 'https://contoso.sharepoint.com/.default' }
        @{ SiteUrl = 'https://contoso.sharepoint.com/sites/HR/'; Scope = 'https://contoso.sharepoint.com/.default' }
        @{ SiteUrl = 'https://contosoeur.sharepoint.com/sites/HR'; Scope = 'https://contosoeur.sharepoint.com/.default' }
    ) {
        $Result = Resolve-CIPPSharePointLibraryRootUri -TenantFilter 'contoso.onmicrosoft.com' -ListId '11111111-1111-1111-1111-111111111111' -SiteUrl $SiteUrl

        $Site = $SiteUrl.TrimEnd('/')
        $script:Calls.Uri | Should -BeExactly @("$Site/_api/web/lists(guid'11111111-1111-1111-1111-111111111111')?`$select=RootFolder/ServerRelativeUrl&`$expand=RootFolder")
        $script:Calls.Scope | Should -BeExactly @($Scope)
        $Result.SiteUrl | Should -BeExactly $Site
        $Result.LibraryRootUri | Should -BeExactly "$(([uri]$Site).GetLeftPart('Authority'))/sites/HR/Shared Documents"
        $Result.ServerRelativeUrl | Should -BeExactly '/sites/HR/Shared Documents'
    }

    It 'refuses a site address that carries a query' {
        { Resolve-CIPPSharePointLibraryRootUri -TenantFilter 'contoso.onmicrosoft.com' -ListId '11111111-1111-1111-1111-111111111111' -SiteUrl 'https://contoso.sharepoint.com/sites/HR/_api/web/lists?x=' } |
            Should -Throw -ExceptionType ([System.ArgumentException]) -ExpectedMessage '*is not a site URL*'
        $script:Calls.Count | Should -Be 0
    }
}
