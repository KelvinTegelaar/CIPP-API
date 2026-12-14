# A user's own preference wins over the organisation default unless an admin enforces the setting.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity {
        param($TableName, $Filter)
        if ($Filter -match "RowKey eq 'allUsers'") { return $script:Store['allUsers'] }
        if ($Filter -match "RowKey eq 'me@contoso.com'") { return $script:Store['me@contoso.com'] }
    }
    function Add-CIPPAzDataTableEntity {
        param($TableName, $Entity, [switch]$Force)
        $script:Store[$Entity.RowKey] = [pscustomobject]$Entity
    }
    function Write-LogMessage { param($headers, $API, $message, $Sev, $tenant) }
    function Get-NormalizedError { param($message) $message }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Test-CIPPHtmlIsEmpty.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPUserSettings.ps1')
    $Http = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings'
    . (Join-Path $Http 'Invoke-ExecUserSettings.ps1')
    . (Join-Path $Http 'Invoke-ExecUserDefaults.ps1')

    function Set-Row($RowKey, $Data) {
        $script:Store[$RowKey] = [pscustomobject]@{ PartitionKey = 'UserSettings'; RowKey = $RowKey; JSON = ($Data | ConvertTo-Json -Depth 10 -Compress) }
    }
    $Principal = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"userDetails":"me@contoso.com"}'))
    function Send($Endpoint, $Body) {
        & $Endpoint -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'Test' }; Headers = @{ 'x-ms-client-principal' = $Principal }; Body = ($Body | ConvertTo-Json -Depth 10 | ConvertFrom-Json) })
    }
}

Describe 'Get-CIPPUserSettings' {
    BeforeEach { $script:Store = @{} }

    It 'applies the user''s own value over the organisation default' {
        Set-Row 'allUsers' @{ showRecentTenants = $true; compactNav = $false }
        Set-Row 'me@contoso.com' @{ showRecentTenants = $false; compactNav = $false }
        $Resolved = Get-CIPPUserSettings -Username 'me@contoso.com'
        $Resolved.Settings.showRecentTenants | Should -BeFalse
        $Resolved.OrgDefaults.showRecentTenants | Should -BeTrue
    }

    It 'trims the user row to what differs, so a later default change reaches the user' {
        Set-Row 'allUsers' @{ showRecentTenants = $true; tablePageSize = @{ value = '25' } }
        Set-Row 'me@contoso.com' @{ showRecentTenants = $false; tablePageSize = @{ value = '25' }; tableViewMode = 'cards' }
        $null = Get-CIPPUserSettings -Username 'me@contoso.com'
        $script:Store['me@contoso.com'].JSON | Should -Be '{"showRecentTenants":false}'
        Set-Row 'allUsers' @{ showRecentTenants = $true; tablePageSize = @{ value = '100' } }
        (Get-CIPPUserSettings -Username 'me@contoso.com').Settings.tablePageSize.value | Should -Be '100'
    }

    It 'ignores the user''s value for an enforced setting' {
        Set-Row 'allUsers' @{ usageLocation = @{ value = 'GB' }; enforcedSettings = @('usageLocation') }
        Set-Row 'me@contoso.com' @{ usageLocation = @{ value = 'US' } }
        $Resolved = Get-CIPPUserSettings -Username 'me@contoso.com'
        $Resolved.Settings.usageLocation.value | Should -Be 'GB'
        $Resolved.Enforced | Should -Be @('usageLocation')
    }

    It 'never lets a user-only setting be enforced' {
        Set-Row 'allUsers' @{ compactNav = $false; enforcedSettings = @('compactNav') }
        Set-Row 'me@contoso.com' @{ compactNav = $true }
        $Resolved = Get-CIPPUserSettings -Username 'me@contoso.com'
        $Resolved.Settings.compactNav | Should -BeTrue
        $Resolved.Enforced | Should -BeNullOrEmpty
    }

    It 'keeps configured organisation offboarding defaults winning on rows saved before enforcement' {
        Set-Row 'allUsers' @{ offboardingDefaults = @{ RevokeSessions = $true } }
        Set-Row 'me@contoso.com' @{ offboardingDefaults = @{ DeleteUser = $true } }
        $Resolved = Get-CIPPUserSettings -Username 'me@contoso.com'
        $Resolved.Settings.offboardingDefaults.DeleteUser | Should -BeNullOrEmpty
        $Resolved.Enforced | Should -Be @('offboardingDefaults')
        $Resolved.OffboardingDefaultsSource | Should -Be 'allUsers'
    }

    It 'lets a user override offboarding defaults once the admin stops enforcing them' {
        Set-Row 'allUsers' @{ offboardingDefaults = @{ RevokeSessions = $true }; enforcedSettings = @() }
        Set-Row 'me@contoso.com' @{ offboardingDefaults = @{ DeleteUser = $true } }
        $Resolved = Get-CIPPUserSettings -Username 'me@contoso.com'
        $Resolved.Settings.offboardingDefaults.DeleteUser | Should -BeTrue
        $Resolved.OffboardingDefaultsSource | Should -Be 'user'
    }

    It 'keeps the login hint personal when portal links are enforced' {
        Set-Row 'allUsers' @{ portalLinks = @{ M365_Portal = $true; Azure_Portal = $false }; enforcedSettings = @('portalLinks') }
        Set-Row 'me@contoso.com' @{ portalLinks = @{ M365_Portal = $false; Azure_Portal = $true; Login_Hint = $true } }
        $Links = (Get-CIPPUserSettings -Username 'me@contoso.com').Settings.portalLinks
        $Links.M365_Portal | Should -BeTrue
        $Links.Azure_Portal | Should -BeFalse
        $Links.Login_Hint | Should -BeTrue
    }

    It 'returns nothing to apply when neither row exists' {
        @((Get-CIPPUserSettings -Username 'me@contoso.com').Settings.PSObject.Properties).Count | Should -Be 0
    }
}

Describe 'saving user settings' {
    BeforeEach { $script:Store = @{} }

    It 'saves a personal change to the caller''s row only, without enforced settings' {
        Set-Row 'allUsers' @{ usageLocation = @{ value = 'GB' }; compactNav = $false; enforcedSettings = @('usageLocation') }
        $null = Send Invoke-ExecUserSettings @{ user = 'allUsers'; currentSettings = @{ usageLocation = @{ value = 'US' }; compactNav = $true } }
        $script:Store['me@contoso.com'].JSON | Should -Be '{"compactNav":true}'
        ($script:Store['allUsers'].JSON | ConvertFrom-Json).usageLocation.value | Should -Be 'GB'
    }

    It 'saves organisation defaults with only enforceable settings enforced and no login hint' {
        $Response = Send Invoke-ExecUserDefaults @{
            currentSettings  = @{ compactNav = $true; portalLinks = @{ M365_Portal = $true; Login_Hint = $true }; tableViewMode = 'cards' }
            enforcedSettings = @('portalLinks', 'compactNav')
        }
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        $Saved = $script:Store['allUsers'].JSON | ConvertFrom-Json
        $Saved.enforcedSettings | Should -Be @('portalLinks')
        $Saved.compactNav | Should -BeTrue
        $Saved.portalLinks.PSObject.Properties.Name | Should -Be @('M365_Portal')
        $Saved.PSObject.Properties.Name | Should -Not -Contain 'tableViewMode'
    }

    It 'clears an organisation default when the field is emptied, keeping fields the form does not own' {
        Set-Row 'allUsers' @{ defaultTestSuite = @{ value = 'cis' }; compactNav = $true; paletteMode = 'dark' }
        $null = Send Invoke-ExecUserDefaults @{ currentSettings = @{ defaultTestSuite = $null; compactNav = $true }; enforcedSettings = @() }
        $Saved = $script:Store['allUsers'].JSON | ConvertFrom-Json
        $Saved.PSObject.Properties.Name | Should -Not -Contain 'defaultTestSuite'
        $Saved.compactNav | Should -BeTrue
        $Saved.paletteMode | Should -Be 'dark'
    }
}
