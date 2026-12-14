# Organisation bookmark groups reach everyone, or only the roles a group is assigned to.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity {
        param($TableName, $Filter)
        if (-not $TableName) { throw 'No table given' }
        if ($Filter -match "PartitionKey eq '(\w+)' and RowKey eq '([^']+)'") { return $script:Store["$($Matches[1])/$($Matches[2])"] }
    }
    function Add-CIPPAzDataTableEntity {
        param($TableName, $Entity, [switch]$Force)
        $script:Store["$($Entity.PartitionKey)/$($Entity.RowKey)"] = [pscustomobject]$Entity
    }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant) }
    function Get-NormalizedError { param($message) $message }
    function Get-CIPPAccessRole { param($Request, $Headers) $script:Roles }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Test-CIPPHtmlIsEmpty.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPUserSettings.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ExecOrgBookmarks.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Identity/Administration/Users/Invoke-ListUserSettings.ps1')

    $Principal = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"userDetails":"me@contoso.com"}'))
    function Send($Endpoint, $Body) {
        & $Endpoint -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'Test' }; Headers = @{ 'x-ms-client-principal' = $Principal }; Body = ($Body | ConvertTo-Json -Depth 10 | ConvertFrom-Json) })
    }
    $Groups = @(
        @{ name = 'Everyone'; roles = @(); bookmarks = @(@{ path = '/identity/administration/users'; label = 'Users' }) }
        @{ name = 'Helpdesk'; roles = @('helpdesk'); bookmarks = @(@{ path = '/email/administration/mailboxes'; label = 'Mailboxes' }) }
    )
}

Describe 'Organisation bookmarks' {
    BeforeEach {
        $script:Store = @{}
        $script:Roles = @('readonly')
        $null = Send Invoke-ExecOrgBookmarks @{ groups = $Groups }
    }

    It 'shows a user only the groups for everyone and for their roles' {
        (Send Invoke-ListUserSettings @{}).Body.OrgBookmarks.name | Should -Be @('Everyone')
        $script:Roles = @('readonly', 'Helpdesk')
        (Send Invoke-ListUserSettings @{}).Body.OrgBookmarks.name | Should -Be @('Everyone', 'Helpdesk')
    }

    It 'does not tell users which roles a group is assigned to' {
        (Send Invoke-ListUserSettings @{}).Body.OrgBookmarks[0].PSObject.Properties.Name | Should -Not -Contain 'roles'
    }

    It 'still returns the user''s own bookmarks' {
        $script:Store['UserBookmarks/me@contoso.com'] = [pscustomobject]@{ JSON = '[{"path":"/","label":"Home"}]' }
        (Send Invoke-ListUserSettings @{}).Body.UserBookmarks.label | Should -Be 'Home'
    }

    It 'keeps only in-app paths, once each' {
        $null = Send Invoke-ExecOrgBookmarks @{ groups = @(@{ name = 'Mixed'; roles = @(); bookmarks = @(
                        @{ path = '/tenant/standards'; label = 'Standards' }
                        @{ path = '/tenant/standards'; label = 'Again' }
                        @{ path = 'https://example.com'; label = 'External' }
                        @{ path = '//example.com'; label = 'Protocol relative' }
                        @{ path = 'javascript:alert(1)'; label = 'Script' }
                    )
                }, @{ name = ' '; bookmarks = @() }) }
        $Saved = (Send Invoke-ExecOrgBookmarks @{}).Body.Results
        $Saved.Count | Should -Be 1
        $Saved[0].bookmarks.label | Should -Be @('Standards')
    }

    It 'lists every group with its roles for the admin page' {
        (Send Invoke-ExecOrgBookmarks @{}).Body.Results[1].roles | Should -Be @('helpdesk')
    }
}
