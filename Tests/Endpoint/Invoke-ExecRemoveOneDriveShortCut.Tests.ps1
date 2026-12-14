# Pester tests for Invoke-ExecRemoveOneDriveShortCut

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

    function New-GraphGetRequest { param($uri, $tenantid, $asapp, $extraHeaders) }
    function New-GraphPOSTRequest { param($uri, $tenantid, $type, $asapp) }
    function Write-LogMessage { param($API, $tenant, $headers, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = $Exception.Exception.Message } }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Identity/Administration/Users/Invoke-ExecRemoveOneDriveShortCut.ps1')

    function Invoke-Remove {
        param($Id)
        Invoke-ExecRemoveOneDriveShortCut -Request ([PSCustomObject]@{
                Params  = @{ CIPPEndpoint = 'ExecRemoveOneDriveShortCut' }
                Headers = @{}
                Body    = [PSCustomObject]@{ tenantFilter = 'contoso.onmicrosoft.com'; username = 'user@contoso.com'; id = $Id; name = 'Docs' }
            })
    }
}

Describe 'Invoke-ExecRemoveOneDriveShortCut' {
    BeforeEach {
        $script:RootChildren = @(
            [PSCustomObject]@{ id = '01ROOTFOLDER' }
            [PSCustomObject]@{ id = '01ROOTSHORTCUT'; remoteItem = [PSCustomObject]@{ id = 'r1' } }
        )
        $script:ShortcutsChildren = @(
            [PSCustomObject]@{ id = '01FOLDERFILE' }
            [PSCustomObject]@{ id = '01FOLDERSHORTCUT'; remoteItem = [PSCustomObject]@{ id = 'r2' } }
        )
        Mock New-GraphGetRequest { $script:RootChildren } -ParameterFilter { $uri -like '*/drive/root/children?*' }
        Mock New-GraphGetRequest { $script:ShortcutsChildren } -ParameterFilter { $uri -like '*/drive/special/shortcuts/children?*' }
        Mock New-GraphPOSTRequest { }
        Mock Write-LogMessage { }
    }

    It 'answers 400 without a Graph call for the id <Name>' -ForEach @(
        @{ Name = 'that is a path address'; Id = 'root:/Finance Archive:' }
        @{ Name = 'that names a sub-resource'; Id = 'root/permissions/x' }
        @{ Name = 'that carries a query'; Id = '01ABC?x=1' }
        @{ Name = 'that ends in a line break'; Id = "01ABC`n" }
        @{ Name = 'that is a list of ids'; Id = @('01ABC', '01DEF') }
    ) {
        $Response = Invoke-Remove -Id $Id

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        $Response.Body.Results | Should -BeLike '*is not a valid OneDrive item id*'
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'removes a shortcut listed in the OneDrive root, by the id Graph returned' {
        $Response = Invoke-Remove -Id '01rootshortcut'

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $Response.Body.Results | Should -Be "Removed OneDrive shortcut 'Docs' for user@contoso.com"
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -eq 'https://graph.microsoft.com/beta/users/user%40contoso.com/drive/root/children?$select=id,remoteItem' -and
            $tenantid -eq 'contoso.onmicrosoft.com' -and $asapp -eq $true -and $extraHeaders.Prefer -eq 'Include-Feature=AddToOneDrive'
        }
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $uri -ceq 'https://graph.microsoft.com/beta/users/user%40contoso.com/drive/items/01ROOTSHORTCUT' -and
            $tenantid -eq 'contoso.onmicrosoft.com' -and $type -eq 'DELETE' -and $asapp -eq $true
        }
    }

    It 'removes a shortcut listed in the Shortcuts folder' {
        $Response = Invoke-Remove -Id '01FOLDERSHORTCUT'

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke New-GraphGetRequest -Times 2 -Exactly
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter {
            $uri -eq 'https://graph.microsoft.com/beta/users/user%40contoso.com/drive/special/shortcuts/children?$select=id,remoteItem' -and
            $tenantid -eq 'contoso.onmicrosoft.com' -and $asapp -eq $true -and $extraHeaders.Prefer -eq 'Include-Feature=AddToOneDrive'
        }
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $uri -eq 'https://graph.microsoft.com/beta/users/user%40contoso.com/drive/items/01FOLDERSHORTCUT' -and $type -eq 'DELETE'
        }
    }

    It 'answers 400 and deletes nothing for an id that is <Name>' -ForEach @(
        @{ Name = 'listed in the OneDrive root without remoteItem'; Id = '01ROOTFOLDER' }
        @{ Name = 'listed in the Shortcuts folder without remoteItem'; Id = '01FOLDERFILE' }
        @{ Name = 'not listed'; Id = '01ELSEWHERE' }
    ) {
        $Response = Invoke-Remove -Id $Id

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::BadRequest)
        $Response.Body.Results | Should -BeLike '*is not a OneDrive shortcut*'
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    It 'removes a root shortcut when the Shortcuts folder does not exist' {
        Mock New-GraphGetRequest { throw 'The resource could not be found.' } -ParameterFilter { $uri -like '*/drive/special/shortcuts/children?*' }

        $Response = Invoke-Remove -Id '01ROOTSHORTCUT'

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly
    }

    It 'accepts the id shape <_>' -ForEach @(
        '01ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
        'D4648F06C91D9D3D!54927'
        'i-docs'
        'item_1'
    ) {
        $script:RootChildren = @([PSCustomObject]@{ id = $_; remoteItem = [PSCustomObject]@{ id = 'r1' } })

        (Invoke-Remove -Id $_).StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly
    }

    It 'logs the removal under the tenant' {
        $null = Invoke-Remove -Id '01ROOTSHORTCUT'

        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $tenant -eq 'contoso.onmicrosoft.com' -and $Sev -eq 'Info' }
    }

    It 'logs a failure under the tenant and answers 500 when the <Name> cannot be listed' -ForEach @(
        @{ Name = 'OneDrive root'; Folder = 'root'; Id = '01ROOTSHORTCUT' }
        @{ Name = 'Shortcuts folder'; Folder = 'special/shortcuts'; Id = '01FOLDERSHORTCUT' }
    ) {
        Mock New-GraphGetRequest { throw 'Graph is unavailable' } -ParameterFilter { $uri -like "*/drive/$Folder/children?*" }

        $Response = Invoke-Remove -Id $Id

        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::InternalServerError)
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $tenant -eq 'contoso.onmicrosoft.com' -and $Sev -eq 'Error' }
    }
}
