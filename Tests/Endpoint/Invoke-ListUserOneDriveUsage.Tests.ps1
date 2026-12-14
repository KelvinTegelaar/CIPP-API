BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }
    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function New-GraphGetRequest { param($uri, $tenantid, $asapp) }
    function Get-NormalizedError { param($Message) $Message }
    . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Get-CippErrorStatusCode.ps1' -File | Select-Object -First 1 -ExpandProperty FullName)
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ListUserOneDriveUsage.ps1' -File |
        Select-Object -First 1 -ExpandProperty FullName
    . $FunctionPath

    function New-OneDriveUsageRequest {
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ListUserOneDriveUsage' }
            Headers = @{}
            Query   = [pscustomobject]@{ tenantFilter = 'contoso.com'; userId = 'user-1' }
        }
    }
}

Describe 'Invoke-ListUserOneDriveUsage' {
    It 'returns only the storage totals and the web address' {
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'drive-1'; webUrl = 'https://contoso-my.sharepoint.com/personal/user'; quota = [pscustomobject]@{ used = 5; total = 100 } } }
        $Response = Invoke-ListUserOneDriveUsage -Request (New-OneDriveUsageRequest) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        $Response.Body -is [array] | Should -BeTrue
        $Response.Body.Count | Should -Be 1
        $Row = $Response.Body[0]
        $Row.storageUsedInBytes | Should -Be 5
        $Row.storageAllocatedInBytes | Should -Be 100
        $Row.webUrl | Should -Be 'https://contoso-my.sharepoint.com/personal/user'
        @($Row.PSObject.Properties.Name).Count | Should -Be 3
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $uri -like '*/users/user-1/drive?$select=quota,webUrl' -and $tenantid -eq 'contoso.com' -and $asapp }
    }

    It 'answers 404 when the user has no OneDrive' {
        Mock New-GraphGetRequest { throw 'ResourceNotFound: User''s mysite not found.' }
        (Invoke-ListUserOneDriveUsage -Request (New-OneDriveUsageRequest) -TriggerMetadata $null).StatusCode | Should -Be 404
    }

    It 'keeps an access denial as 403 even when the tenant name contains 404' {
        Mock New-GraphGetRequest { throw [System.UnauthorizedAccessException]::new("Graph request denied for 'customer404.onmicrosoft.com': the tenant is excluded from CIPP management.") }
        (Invoke-ListUserOneDriveUsage -Request (New-OneDriveUsageRequest) -TriggerMetadata $null).StatusCode | Should -Be 403
    }

    It 'answers 500 when Graph fails for another reason' {
        Mock New-GraphGetRequest { throw 'Access denied' }
        $Response = Invoke-ListUserOneDriveUsage -Request (New-OneDriveUsageRequest) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Access denied*'
    }

    It 'requires userId' {
        $Request = New-OneDriveUsageRequest
        $Request.Query.userId = $null
        (Invoke-ListUserOneDriveUsage -Request $Request -TriggerMetadata $null).StatusCode | Should -Be 400
    }
}
