# Pester tests for the endpoints that pass a site address to Resolve-CIPPSharePointRestContext

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:EndpointRoot = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Teams-Sharepoint'

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-SharePointAdminLink {
        param($Public, $tenantFilter, $SiteUrl)
        [PSCustomObject]@{ SharePointUrl = 'https://contoso.sharepoint.com'; AdminUrl = 'https://contoso-admin.sharepoint.com' }
    }
    function Write-LogMessage { param($Headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = $Exception.Exception.Message } }
    function Get-NormalizedError { param($Message) $Message }

    foreach ($Helper in 'GraphHelper/Assert-CIPPSharePointHost', 'Resolve-CIPPSharePointRestContext', 'Resolve-CIPPSharePointPermissionScope',
        'Remove-CIPPSPOSiteUser', 'Set-CIPPSharePointPerms', 'Set-CIPPSharePointSiteMember', 'Get-CippErrorStatusCode', 'Get-CippBulkStatusCode') {
        . (Join-Path $RepoRoot "Modules/CIPPCore/Public/$Helper.ps1")
    }
}

Describe 'Endpoints that take a site address' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:GraphObject = [PSCustomObject]@{
            id                = '11111111-1111-1111-1111-111111111111'
            webUrl            = 'https://contoso.sharepoint.com/sites/HR'
            displayName       = 'HR'
            userPrincipalName = 'user@contoso.com'
        }
        function global:New-GraphGetRequest {
            param($uri, $tenantid, $scope, $AsApp, $extraHeaders, [switch]$UseCertificate, [switch]$noPagination, [switch]$ComplexFilter)
            $script:Calls.Add([PSCustomObject]@{ Uri = $uri; Scope = $scope })
            $script:GraphObject
        }
        function global:New-GraphPostRequest {
            param($uri, $tenantid, $scope, $type, $body, $contentType, $AddedHeaders, [switch]$UseCertificate, $AsApp)
            $script:Calls.Add([PSCustomObject]@{ Uri = $uri; Scope = $scope })
            $script:GraphObject
        }
    }

    AfterAll {
        Remove-Item -Path Function:\New-GraphGetRequest, Function:\New-GraphPostRequest -ErrorAction SilentlyContinue
    }

    It 'Invoke-<Endpoint> answers 400 for <Field> that is not a site URL (<Case>)' -ForEach @(
        @{ Endpoint = 'ListSiteStorageComposition'; Case = 'query'; Field = 'SiteUrl'; In = 'Query'; Extra = @{} }
        @{ Endpoint = 'ListSiteRoleDefinitions'; Case = 'query'; Field = 'SiteUrl'; In = 'Query'; Extra = @{} }
        @{ Endpoint = 'ListSiteRecycleBin'; Case = 'query'; Field = 'SiteUrl'; In = 'Query'; Extra = @{} }
        @{ Endpoint = 'ListSiteRecycleBinSummary'; Case = 'query'; Field = 'SiteUrl'; In = 'Query'; Extra = @{} }
        @{ Endpoint = 'ListSiteBrowserPermissions'; Case = 'query'; Field = 'SiteUrl'; In = 'Query'; Extra = @{} }
        @{ Endpoint = 'ListSitePermissions'; Case = 'query'; Field = 'SiteUrl'; In = 'Query'; Extra = @{} }
        @{ Endpoint = 'ListSiteMembers'; Case = 'with a site id'; Field = 'SiteUrl'; In = 'Query'; Extra = @{ SiteId = 'site-a' } }
        @{ Endpoint = 'ListSiteBrowser'; Case = 'with a site id'; Field = 'SiteUrl'; In = 'Query'; Extra = @{ SiteId = 'site-a' } }
        @{ Endpoint = 'ListSiteUserAccess'; Case = 'query'; Field = 'SiteUrl'; In = 'Query'; Extra = @{ UserPrincipalName = 'user@contoso.com' } }
        @{ Endpoint = 'ExecEmptySiteRecycleBin'; Case = 'second stage'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ Stage = 'Second' } }
        @{ Endpoint = 'ExecDeleteRecycleBinItems'; Case = 'one item'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ Ids = @('11111111-1111-1111-1111-111111111111') } }
        @{ Endpoint = 'ExecRestoreRecycleBinItems'; Case = 'one item'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ Ids = @('11111111-1111-1111-1111-111111111111') } }
        @{ Endpoint = 'ExecSiteBrowserPermissions'; Case = 'AddGroupMember'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ Action = 'AddGroupMember'; GroupId = 5 } }
        @{ Endpoint = 'ExecSiteBrowserPermissions'; Case = 'BreakInheritance'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ Action = 'BreakInheritance'; ListId = '11111111-1111-1111-1111-111111111111' } }
        @{ Endpoint = 'ExecSiteBrowserPermissions'; Case = 'AddSiteAdmin'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ Action = 'AddSiteAdmin'; Users = @('user@contoso.com') } }
        @{ Endpoint = 'ExecRemoveLibraryPermission'; Case = 'one principal'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ PrincipalId = 5 } }
        @{ Endpoint = 'ExecSetLibraryInheritance'; Case = 'Break'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ Action = 'Break'; ListId = '11111111-1111-1111-1111-111111111111' } }
        @{ Endpoint = 'ExecSetLibraryPermission'; Case = 'one principal'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ RoleDefinitionId = 1073741826; PrincipalId = 5 } }
        @{ Endpoint = 'ExecRemoveSiteUser'; Case = 'one site'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ user = @{ value = 'user@contoso.com' } } }
        @{ Endpoint = 'ExecRemoveSPOExternalUser'; Case = 'one site'; Field = 'SiteUrls'; In = 'Body'; Extra = @{ LoginName = 'user@contoso.com' } }
        @{ Endpoint = 'ExecSharePointPerms'; Case = 'one user'; Field = 'URL'; In = 'Body'; Extra = @{ UPN = 'owner@contoso.com'; onedriveAccessUser = 'user@contoso.com' } }
        @{ Endpoint = 'ExecSetSharePointMember'; Case = 'one user'; Field = 'URL'; In = 'Body'; Extra = @{ user = @{ value = 'user@contoso.com' }; Role = 'Members'; Add = $true } }
        @{ Endpoint = 'ExecSPOGuestAccess'; Case = 'Expire'; Field = 'SiteUrl'; In = 'Body'; Extra = @{ SiteUserId = 5; Action = 'Expire' } }
    ) {
        . (Join-Path $script:EndpointRoot "Invoke-$Endpoint.ps1")
        $Fields = @{ tenantFilter = 'contoso.onmicrosoft.com'; $Field = 'https://contoso.sharepoint.com/sites/HR/_api/web/lists?x=' } + $Extra
        $Request = [PSCustomObject]@{
            Params  = @{ CIPPEndpoint = $Endpoint }
            Headers = @{}
            Query   = if ($In -eq 'Query') { $Fields } else { @{} }
            Body    = if ($In -eq 'Body') { [PSCustomObject]$Fields } else { @{} }
        }

        $Response = & "Invoke-$Endpoint" -Request $Request

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        "$($Response.Body.Results)" | Should -BeLike '*is not a site URL*'
        $script:Calls.Where({ $_.Scope }).Count | Should -Be 0
    }
}
