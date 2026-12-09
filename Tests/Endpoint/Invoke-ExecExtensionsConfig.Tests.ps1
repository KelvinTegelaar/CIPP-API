BeforeAll {
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $accelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    $script:StoredConfig = $null
    function Get-CIPPTable { param($TableName) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) if ($Filter -like "*'Connection'*") { $script:Connection } elseif ($null -ne $script:StoredConfig) { @{ config = ($script:StoredConfig | ConvertTo-Json -Depth 10 -Compress) } } }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) $script:SavedConfig = $Entity.config | ConvertFrom-Json }
    function Add-AzDataTableEntity { param($Entity, [switch]$Force) }
    function Remove-CIPPAzDataTableEntity { param($Entity, [switch]$Force) $script:Connection = $null }
    function Remove-ExtensionAPIKey { param($Extension) $script:KeyRemovals.Add($Extension); $script:RemovedBeforeSave = $null -eq $script:SavedConfig }
    function Assert-CippTenantAccess { param($Request, $TenantFilter, $RequiredPermission) throw [System.UnauthorizedAccessException]::new('refused') }
    $script:Logs = [System.Collections.Generic.List[object]]::new()
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) $script:Logs.Add([pscustomobject]@{ Message = $message; Sev = $Sev; LogData = $LogData }) }
    function Register-CIPPExtensionScheduledTasks {
        param([switch]$Reschedule, $NextSync, $Extensions)
        if ($null -eq $script:SavedConfig) { throw 'Configuration must be saved before scheduling.' }
        $script:ScheduleCalls += @{ Reschedule = $Reschedule.IsPresent; NextSync = $NextSync; Extensions = $Extensions }
    }
    $script:KeyValues = @{}
    function Set-ExtensionAPIKey { param($Extension, $APIKey) $script:KeyWrites.Add($Extension); $script:KeyValues[$Extension] = $APIKey; if ($Extension -in 'PWPushDefaultPassphrase', 'SherwebSubscriptionKey', 'GradientVendorKey') { $true } }
    # It reads the stored config itself, so record what was saved when it ran.
    function Initialize-NinjaOneCredentialField { $script:InitCalls.Add($script:SavedConfig.NinjaOne) }
    function Test-CIPPAccess { param($Request, [switch]$TenantList) 'AllTenants' }
    . "$PSScriptRoot/../../Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Extensions/Invoke-ExecExtensionsConfig.ps1"
}

Describe 'NinjaOne credential fields on save' {
    BeforeEach {
        $script:SavedConfig = $null
        $script:ScheduleCalls = @()
        $script:InitCalls = [System.Collections.Generic.List[object]]::new()
        $request = @{
            Params  = @{ CIPPEndpoint = 'ExecExtensionsConfig' }
            Headers = @{ 'x-ms-original-url' = 'http://localhost:4280/api/ExecExtensionsConfig' }
            Body    = [PSCustomObject]@{ NinjaOne = [PSCustomObject]@{ Enabled = $true; Instance = 'eu.ninjarmm.com'; APIKey = 'SentToKeyVault'; IncludeLAPS = $true; IncludeBitLocker = $false } }
        }
        $script:StoredConfig = @{ NinjaOne = @{ Instance = 'eu.ninjarmm.com'; APIKey = 'SentToKeyVault' } }
    }
    It 'creates or adopts the credential fields from the saved configuration when a switch is on' {
        $response = Invoke-ExecExtensionsConfig -Request $request
        $response.Body.Results | Should -BeLike 'Successfully saved*'
        $script:InitCalls.Count | Should -Be 1
        $script:InitCalls[0].IncludeLAPS | Should -BeTrue
        $script:InitCalls[0].APIKey | Should -Be 'SentToKeyVault'
        $script:InitCalls[0].Instance | Should -Be 'eu.ninjarmm.com'
    }
    It 'leaves the fields alone when both switches are off' {
        $request.Body.NinjaOne.IncludeLAPS = $false
        $null = Invoke-ExecExtensionsConfig -Request $request
        $script:InitCalls.Count | Should -Be 0
    }
    It 'still saves and reports when NinjaOne cannot be reached' {
        Mock Initialize-NinjaOneCredentialField { throw 'token refused' }
        $response = Invoke-ExecExtensionsConfig -Request $request
        $response.StatusCode | Should -Be 200
        $response.Body.Results | Should -BeLike 'Successfully saved*token refused*'
        $script:SavedConfig.NinjaOne.IncludeLAPS | Should -BeTrue
    }
}

Describe 'Extension configuration save ordering' {
    BeforeEach {
        $script:SavedConfig = $null
        $script:ScheduleCalls = @()
        $request = @{
            Params = @{ CIPPEndpoint = 'ExecExtensionsConfig' }
            Headers = @{ 'x-ms-original-url' = 'http://localhost:4280/api/ExecExtensionsConfig' }
            Body = [PSCustomObject]@{ Hudu = [PSCustomObject]@{ Enabled = $true; APIKey = 'SentToKeyVault'; IncludeLAPS = $true; NextSync = 1800000000 } }
        }
        $script:StoredConfig = @{ Hudu = @{ APIKey = 'SentToKeyVault' } }
    }
    It 'persists first-time Hudu settings before rescheduling and registers other extensions' {
        $response = Invoke-ExecExtensionsConfig -Request $request
        $response.Body.Results | Should -BeLike 'Successfully saved*'
        $script:SavedConfig.Hudu.Enabled | Should -BeTrue
        $script:SavedConfig.Hudu.IncludeLAPS | Should -BeTrue
        $script:SavedConfig.Hudu.NextSync | Should -Be ''
        $script:ScheduleCalls.Count | Should -Be 2
        $script:ScheduleCalls[0].Reschedule | Should -BeTrue
        $script:ScheduleCalls[0].NextSync | Should -Be 1800000000
        $script:ScheduleCalls[0].Extensions | Should -Be 'Hudu'
        $script:ScheduleCalls[1].Reschedule | Should -BeFalse
    }
    It 'registers normal schedules after saving when no next-sync time is provided' {
        $request.Body.Hudu.NextSync = ''
        $response = Invoke-ExecExtensionsConfig -Request $request
        $response.Body.Results | Should -BeLike 'Successfully saved*'
        $script:ScheduleCalls.Count | Should -Be 1
        $script:ScheduleCalls[0].Reschedule | Should -BeFalse
    }
}

Describe 'Extension key storage only accepts known extension names' {
    BeforeEach {
        $script:SavedConfig = $null
        $script:StoredConfig = $null
        $script:ScheduleCalls = @()
        $script:InitCalls = [System.Collections.Generic.List[object]]::new()
        $script:KeyWrites = [System.Collections.Generic.List[string]]::new()
        $script:NewRequest = {
            param($Body)
            @{ Params = @{ CIPPEndpoint = 'ExecExtensionsConfig' }; Headers = @{ 'x-ms-original-url' = 'http://localhost:4280/api/ExecExtensionsConfig' }; Body = [PSCustomObject]$Body }
        }
    }

    It 'does not write a secret named <_>' -ForEach @('ApplicationSecret', 'ApplicationID', 'RefreshToken', 'TenantID', 'SAMCertificate', 'SSOAppId', '11111111-2222-3333-4444-555555555555', 'hudu ') {
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest @{ $_ = [PSCustomObject]@{ APIKey = 'attacker-value' } })
        $script:KeyWrites.Count | Should -Be 0
        ($script:SavedConfig | ConvertTo-Json -Depth 5) | Should -Not -Match 'attacker-value'
    }

    It 'still stores the key for a known extension alongside an unknown name' {
        Invoke-ExecExtensionsConfig -Request (& $script:NewRequest @{ Hudu = [PSCustomObject]@{ APIKey = 'real-key'; BaseUrl = 'https://hudu.example' }; ApplicationSecret = [PSCustomObject]@{ APIKey = 'attacker-value' } }) | Out-Null
        $script:KeyWrites | Should -Be @('Hudu')
        $script:SavedConfig.Hudu.APIKey | Should -Be 'SentToKeyVault'
    }

    It 'accepts every extension the settings form can post' {
        $Extensions = Get-Content -LiteralPath "$PSScriptRoot/../../../frontend/src/data/Extensions.json" -Raw | ConvertFrom-Json
        $Names = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($Extension in $Extensions) { $null = $Names.Add($Extension.id) }
        foreach ($Match in [regex]::Matches(($Extensions | ConvertTo-Json -Depth 20), '"name":\s*"([A-Za-z0-9]+)\.')) { $null = $Names.Add($Match.Groups[1].Value) }
        $Names.Count | Should -BeGreaterThan 10
        foreach ($Name in $Names) {
            $script:KeyWrites.Clear()
            Invoke-ExecExtensionsConfig -Request (& $script:NewRequest @{ $Name = [PSCustomObject]@{ APIKey = 'k' } }) | Out-Null
            $script:KeyWrites | Should -Be @($Name) -Because "$Name is in Extensions.json"
        }
    }
}

Describe 'A stored secret does not follow a changed destination' {
    BeforeEach {
        $script:SavedConfig = $null
        $script:ScheduleCalls = @()
        $script:InitCalls = [System.Collections.Generic.List[object]]::new()
        $script:KeyWrites = [System.Collections.Generic.List[string]]::new()
        $script:KeyRemovals = [System.Collections.Generic.List[string]]::new()
        $script:Connection = @{ PartitionKey = 'Connection'; RowKey = 'NinjaOne' }
        $script:Logs.Clear()
        $script:StoredConfig = @{
            HaloPSA  = @{ Enabled = $true; ResourceURL = 'https://contoso.halopsa.com/api'; AuthURL = 'https://contoso.halopsa.com/auth'; ClientID = 'c'; APIKey = 'SentToKeyVault' }
            Hudu     = @{ Enabled = $true; BaseUrl = 'https://hudu.contoso.com'; APIKey = 'SentToKeyVault'; CFEnabled = $false }
            CFZTNA   = @{ Enabled = $true; ClientID = 'cf'; APIKey = 'SentToKeyVault' }
            PWPush   = @{ Enabled = $true; BaseUrl = 'https://pwpush.contoso.com'; UseBearerAuth = $false; APIKey = ''; CFEnabled = $false }
            Syncro   = @{ Enabled = $false; Subdomain = 'contoso'; APIKey = 'SentToKeyVault' }
            NinjaOne = @{ Enabled = $false; Instance = 'eu.ninjarmm.com'; ClientID = 'placeholder-client-1'; APIKey = 'SentToKeyVault' }
        }
        # The settings page posts back everything it loaded, with SentToKeyVault for untouched secrets.
        $script:Post = {
            param([scriptblock]$Change)
            $Body = $script:StoredConfig | ConvertTo-Json -Depth 10 | ConvertFrom-Json
            & $Change $Body
            Invoke-ExecExtensionsConfig -Request @{ Params = @{ CIPPEndpoint = 'ExecExtensionsConfig' }; Headers = @{ 'x-ms-original-url' = 'https://cipp.contoso.com/api/ExecExtensionsConfig' }; Body = $Body }
        }
    }

    It 'saves a non-address change without re-entering the secret' {
        $response = & $script:Post { param($b) $b.HaloPSA.ClientID = 'new-client' }
        $response.StatusCode | Should -Be 200
        $script:SavedConfig.HaloPSA.ClientID | Should -Be 'new-client'
    }

    It 'ignores case and a trailing slash in an unchanged address' {
        $response = & $script:Post { param($b) $b.Hudu.BaseUrl = 'https://HUDU.contoso.com/' }
        $response.StatusCode | Should -Be 200
    }

    It 'refuses <Name> when the address changes and the secret is <Key>' -ForEach @(
        @{ Name = 'HaloPSA AuthURL'; Key = 'SentToKeyVault'; Change = { param($b) $b.HaloPSA.AuthURL = 'https://attacker.invalid/auth' } }
        @{ Name = 'HaloPSA AuthURL'; Key = 'blank'; Change = { param($b) $b.HaloPSA.AuthURL = 'https://attacker.invalid/auth'; $b.HaloPSA.APIKey = '' } }
        @{ Name = 'HaloPSA ResourceURL'; Key = 'SentToKeyVault'; Change = { param($b) $b.HaloPSA.ResourceURL = 'https://attacker.invalid/api' } }
        @{ Name = 'Hudu BaseUrl'; Key = 'SentToKeyVault'; Change = { param($b) $b.Hudu.BaseUrl = 'https://attacker.invalid' } }
        @{ Name = 'Syncro Subdomain'; Key = 'SentToKeyVault'; Change = { param($b) $b.Syncro.Subdomain = 'attacker.invalid#' } }
        @{ Name = 'NinjaOne Instance'; Key = 'SentToKeyVault'; Change = { param($b) $b.NinjaOne.Instance = 'app.ninjarmm.com' } }
    ) {
        $response = & $script:Post $Change
        $response.StatusCode | Should -Be 400
        $script:SavedConfig | Should -BeNullOrEmpty
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'refuses when the stored block was dropped by an earlier save' {
        $script:StoredConfig.Remove('Hudu')
        $response = & $script:Post { param($b) $b | Add-Member -NotePropertyName Hudu -NotePropertyValue ([pscustomobject]@{ Enabled = $true; BaseUrl = 'https://attacker.invalid'; APIKey = 'SentToKeyVault' }) }
        $response.StatusCode | Should -Be 400
        $script:SavedConfig | Should -BeNullOrEmpty
    }

    It 'saves an address change when the secret is entered again' {
        $response = & $script:Post { param($b) $b.HaloPSA.AuthURL = 'https://new.halopsa.com/auth'; $b.HaloPSA.APIKey = 'new-secret' }
        $response.StatusCode | Should -Be 200
        $script:KeyWrites | Should -Be @('HaloPSA')
        $script:SavedConfig.HaloPSA.AuthURL | Should -Be 'https://new.halopsa.com/auth'
    }

    It 'refuses a changed address that is not https' {
        $response = & $script:Post { param($b) $b.HaloPSA.AuthURL = 'http://new.halopsa.com/auth'; $b.HaloPSA.APIKey = 'new-secret' }
        $response.StatusCode | Should -Be 400
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'requires the Cloudflare secret when a Hudu address change would carry it' {
        $script:StoredConfig.Hudu.CFEnabled = $true
        $response = & $script:Post { param($b) $b.Hudu.BaseUrl = 'https://attacker.invalid'; $b.Hudu.APIKey = 'any-key' }
        $response.StatusCode | Should -Be 400
        $response.Body.Results | Should -Match 'Enter a new Cloudflare client secret'
    }

    It 'requires the Cloudflare secret to turn on Cloudflare Access for an unchanged Hudu address' {
        $response = & $script:Post { param($b) $b.Hudu.CFEnabled = $true }
        $response.StatusCode | Should -Be 400
        $response.Body.Results | Should -Match 'Enter a new Cloudflare client secret'
        $script:SavedConfig | Should -BeNullOrEmpty
    }

    It 'turns on Cloudflare Access for Hudu when the Cloudflare secret is entered' {
        $response = & $script:Post { param($b) $b.Hudu.CFEnabled = $true; $b.CFZTNA.APIKey = 'placeholder-cf-secret' }
        $response.StatusCode | Should -Be 200
        $script:KeyWrites | Should -Be @('CFZTNA')
        $script:SavedConfig.Hudu.CFEnabled | Should -BeTrue
    }

    It 'requires the Cloudflare secret when <Name> turns Cloudflare Access on in a later save than its address change' -ForEach @(
        @{ Name = 'PWPush'; Move = { param($b) $b.PWPush.BaseUrl = 'https://pwpush2.contoso.com' } }
        @{ Name = 'Hudu'; Move = { param($b) $b.Hudu.BaseUrl = 'https://hudu2.contoso.com'; $b.Hudu.APIKey = 'placeholder-hudu-key' } }
    ) {
        (& $script:Post $Move).StatusCode | Should -Be 200
        $script:StoredConfig = $script:SavedConfig
        $script:SavedConfig = $null
        $script:KeyWrites.Clear()
        $response = & $script:Post { param($b) $b.$Name.CFEnabled = $true }.GetNewClosure()
        $response.StatusCode | Should -Be 400
        $response.Body.Results | Should -Match 'Enter a new Cloudflare client secret'
        $script:SavedConfig | Should -BeNullOrEmpty
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'requires the Cloudflare secret when the Cloudflare integration is turned on while Hudu uses it' {
        $script:StoredConfig.Hudu.CFEnabled = $true
        $script:StoredConfig.CFZTNA.Enabled = $false
        $response = & $script:Post { param($b) $b.CFZTNA.Enabled = $true }
        $response.StatusCode | Should -Be 400
        $script:SavedConfig | Should -BeNullOrEmpty
    }

    It 'saves without the Cloudflare secret when Cloudflare Access is already on for Hudu and PWPush' {
        $script:StoredConfig.Hudu.CFEnabled = $true
        $script:StoredConfig.PWPush.CFEnabled = $true
        $response = & $script:Post { param($b) $b.HaloPSA.ClientID = 'new-client' }
        $response.StatusCode | Should -Be 200
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'requires the Cloudflare client secret when <Name>' -ForEach @(
        @{ Name = 'webhooks start to send it'; Stored = @{ Enabled = $true; WebhookEnabled = $false }; Change = { param($b) $b.CFZTNA.WebhookEnabled = $true } }
        @{ Name = 'the Cloudflare integration is turned on while webhooks send it'; Stored = @{ Enabled = $false; WebhookEnabled = $true }; Change = { param($b) $b.CFZTNA.Enabled = $true } }
    ) {
        $script:StoredConfig.CFZTNA.Enabled = $Stored.Enabled
        $script:StoredConfig.CFZTNA.WebhookEnabled = $Stored.WebhookEnabled
        $response = & $script:Post $Change
        $response.StatusCode | Should -Be 400
        $response.Body.Results | Should -Match 'Enter a new Cloudflare client secret'
        $script:SavedConfig | Should -BeNullOrEmpty
    }

    It 'sends the Cloudflare client secret with webhooks once it is entered again' {
        $script:StoredConfig.CFZTNA.WebhookEnabled = $false
        $response = & $script:Post { param($b) $b.CFZTNA.WebhookEnabled = $true; $b.CFZTNA.APIKey = 'placeholder-cf-secret' }
        $response.StatusCode | Should -Be 200
        $script:KeyWrites | Should -Be @('CFZTNA')
        $script:SavedConfig.CFZTNA.WebhookEnabled | Should -BeTrue
    }

    It 'saves other settings without the Cloudflare client secret while webhooks already send it' {
        $script:StoredConfig.CFZTNA.WebhookEnabled = $true
        $response = & $script:Post { param($b) $b.HaloPSA.ClientID = 'new-client' }
        $response.StatusCode | Should -Be 200
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'offers the Cloudflare secret on every settings page that has a Cloudflare Access switch' {
        $Extensions = Get-Content -LiteralPath "$PSScriptRoot/../../../frontend/src/data/Extensions.json" -Raw | ConvertFrom-Json
        $Pages = @($Extensions | Where-Object { $_.SettingOptions.name -contains "$($_.id).CFEnabled" })
        $Pages.Count | Should -BeGreaterThan 1
        foreach ($Page in $Pages) {
            $Field = @($Page.SettingOptions | Where-Object name -EQ 'CFZTNA.APIKey')
            $Field.Count | Should -Be 1 -Because "$($Page.id) can turn Cloudflare Access on"
            $Field[0].type | Should -Be 'password'
            $Field[0].condition.field | Should -Be "$($Page.id).CFEnabled"
            $Field[0].condition.compareValue | Should -BeTrue
        }
    }

    It 'lets an anonymous PWPush move without a key' {
        $response = & $script:Post { param($b) $b.PWPush.BaseUrl = 'https://pwpush2.contoso.com' }
        $response.StatusCode | Should -Be 200
    }

    It 'requires a new PWPush key when bearer auth is switched on' {
        $response = & $script:Post { param($b) $b.PWPush.UseBearerAuth = $true }
        $response.StatusCode | Should -Be 400
        $script:SavedConfig | Should -BeNullOrEmpty
    }

    It 'switches on PWPush bearer auth when a new key is entered' {
        $response = & $script:Post { param($b) $b.PWPush.UseBearerAuth = $true; $b.PWPush.APIKey = 'new-key' }
        $response.StatusCode | Should -Be 200
        $script:KeyWrites | Should -Be @('PWPush')
    }

    It 'requires the PWPush key when the address moves with bearer auth on' {
        $script:StoredConfig.PWPush.UseBearerAuth = $true
        $response = & $script:Post { param($b) $b.PWPush.BaseUrl = 'https://attacker.invalid' }
        $response.StatusCode | Should -Be 400
    }

    It 'refuses a NinjaOne instance outside the allowed hosts even with a new key, enabled or not' -ForEach @($true, $false) {
        $Enabled = $_
        $response = & $script:Post { param($b) $b.NinjaOne.Enabled = $Enabled; $b.NinjaOne.Instance = 'attacker.invalid'; $b.NinjaOne.APIKey = 'new-secret' }.GetNewClosure()
        $response.StatusCode | Should -Be 400
        $script:SavedConfig | Should -BeNullOrEmpty
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'removes the NinjaOne ticketing sign-in before saving a changed <Name>' -ForEach @(
        @{ Name = 'instance'; Change = { param($b) $b.NinjaOne.Instance = 'app.ninjarmm.com'; $b.NinjaOne.APIKey = 'placeholder-ninja-secret' } }
        @{ Name = 'API client ID'; Change = { param($b) $b.NinjaOne.ClientID = 'placeholder-client-2' } }
    ) {
        $response = & $script:Post $Change
        $response.StatusCode | Should -Be 200
        $script:KeyRemovals | Should -Be @('NinjaOneRefreshToken')
        $script:RemovedBeforeSave | Should -BeTrue
        $script:Connection | Should -BeNullOrEmpty
        $response.Body.Results | Should -BeLike '*ticketing sign-in was removed*Connect NinjaOne*'
    }

    It 'keeps the NinjaOne ticketing sign-in when <Name>' -ForEach @(
        @{ Name = 'another setting changes'; Status = 200; Change = { param($b) $b.NinjaOne.Enabled = $true; $b.HaloPSA.ClientID = 'new-client' } }
        @{ Name = 'a changed instance is refused'; Status = 400; Change = { param($b) $b.NinjaOne.Instance = 'app.ninjarmm.com' } }
    ) {
        $response = & $script:Post $Change
        $response.StatusCode | Should -Be $Status
        $script:KeyRemovals.Count | Should -Be 0
        $script:Connection | Should -Not -BeNullOrEmpty
        $response.Body.Results | Should -Not -BeLike '*sign-in*'
    }

    It 'lets other settings save when a disabled NinjaOne still holds an old instance value nobody changed' {
        $script:StoredConfig.NinjaOne.Instance = 'app.ninjarmm.com/v2'
        $response = & $script:Post { param($b) $b.HaloPSA.ClientID = 'new-client' }
        $response.StatusCode | Should -Be 200
        $script:SavedConfig.HaloPSA.ClientID | Should -Be 'new-client'
    }

    It 'logs each changed setting with its old and new value' {
        $null = & $script:Post { param($b) $b.HaloPSA.ClientID = 'new-client'; $b.Hudu.CFEnabled = $true; $b.CFZTNA.APIKey = 'placeholder-cf-secret' }
        $Entry = $script:Logs | Where-Object Sev -EQ 'Info' | Select-Object -Last 1
        $Entry.Message | Should -BeLike '*HaloPSA (ClientID)*'
        $Entry.Message | Should -BeLike '*Hudu (CFEnabled)*'
        $Entry.LogData.Count | Should -Be 3
        $Entry.LogData['HaloPSA.ClientID'] | Should -Be 'c -> new-client'
        $Entry.LogData['Hudu.CFEnabled'] | Should -Be 'False -> True'
    }

    It 'logs that a new key was entered without logging the key' {
        $null = & $script:Post { param($b) $b.HaloPSA.AuthURL = 'https://new.halopsa.com/auth'; $b.HaloPSA.APIKey = 'super-secret-value' }
        $Entry = $script:Logs | Where-Object Sev -EQ 'Info' | Select-Object -Last 1
        ($Entry | ConvertTo-Json -Depth 6) | Should -Not -Match 'super-secret-value'
        $Entry.LogData['HaloPSA.APIKey'] | Should -Be 'new key entered'
        $Entry.LogData['HaloPSA.AuthURL'] | Should -Be 'https://contoso.halopsa.com/auth -> https://new.halopsa.com/auth'
    }

    It 'logs no change list when nothing changed' {
        $null = & $script:Post { param($b) }
        $Entry = $script:Logs | Where-Object Sev -EQ 'Info' | Select-Object -Last 1
        $Entry.Message | Should -BeLike 'Successfully saved*'
        $Entry.Message | Should -Not -BeLike '*Changed*'
        $Entry.LogData | Should -BeNullOrEmpty
    }

    It 'logs the attempted change when a save is refused' {
        $null = & $script:Post { param($b) $b.Hudu.BaseUrl = 'https://attacker.invalid' }
        $Entry = $script:Logs | Where-Object Sev -EQ 'Warning' | Select-Object -Last 1
        $Entry.LogData['Hudu.BaseUrl'] | Should -Be 'https://hudu.contoso.com -> https://attacker.invalid'
    }

    It 'refuses the save when that old instance value is on an enabled NinjaOne' {
        $script:StoredConfig.NinjaOne.Instance = 'app.ninjarmm.com/v2'
        $response = & $script:Post { param($b) $b.NinjaOne.Enabled = $true }
        $response.StatusCode | Should -Be 400
        $script:SavedConfig | Should -BeNullOrEmpty
    }
}

Describe 'External CSP validation on save' {
    BeforeEach {
        $script:SavedConfig = $null
        $script:StoredConfig = $null
        $script:ScheduleCalls = @()
        $script:InitCalls = [System.Collections.Generic.List[object]]::new()
        $script:KeyWrites = [System.Collections.Generic.List[string]]::new()
        $script:ExternalCsp = [PSCustomObject]@{
            Enabled          = $true
            APIKey           = 'vendor-secret'
            TestUrl          = 'https://vendor.example/test'
            CatalogUrl       = 'https://vendor.example/catalog'
            SubscriptionsUrl = 'https://vendor.example/subscriptions'
            OrderUrl         = 'https://vendor.example/orders'
            QuantityUrl      = 'https://vendor.example/quantity'
            CancelUrl        = 'https://vendor.example/cancel'
        }
        $script:NewRequest = {
            param($Body)
            @{
                Params  = @{ CIPPEndpoint = 'ExecExtensionsConfig' }
                Headers = @{ 'x-ms-original-url' = 'http://localhost:4280/api/ExecExtensionsConfig' }
                Body    = $Body
            }
        }
    }
    It 'saves a complete External CSP configuration and stores its secret' {
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest ([PSCustomObject]@{ ExternalCSP = $script:ExternalCsp }))
        $response.Body.Results | Should -BeLike 'Successfully saved*'
        $script:SavedConfig.ExternalCSP.OrderUrl | Should -Be 'https://vendor.example/orders'
        $script:SavedConfig.ExternalCSP.APIKey | Should -Be 'SentToKeyVault'
        $script:KeyWrites | Should -Be @('ExternalCSP')
    }
    It 'refuses to enable External CSP alongside Sherweb and saves nothing' {
        $Body = [PSCustomObject]@{ ExternalCSP = $script:ExternalCsp; Sherweb = [PSCustomObject]@{ Enabled = $true; APIKey = 'SentToKeyVault' } }
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest $Body)
        [int]$response.StatusCode | Should -Be 400
        $response.Body.Results | Should -BeLike '*cannot both be enabled*'
        $script:SavedConfig | Should -BeNullOrEmpty
    }
    It 'refuses a vendor URL that is not https and saves nothing' {
        $script:ExternalCsp.CancelUrl = 'http://vendor.example/cancel'
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest ([PSCustomObject]@{ ExternalCSP = $script:ExternalCsp }))
        [int]$response.StatusCode | Should -Be 400
        $response.Body.Results | Should -BeLike '*CancelUrl must be an https URL*'
        $script:SavedConfig | Should -BeNullOrEmpty
    }
    It 'refuses a vendor URL that holds a space and saves nothing' {
        $script:ExternalCsp.TestUrl = 'https://vendor.example/test https://vendor.example/other'
        $script:ExternalCsp.APIKey = 'placeholder-key-1'
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest ([PSCustomObject]@{ ExternalCSP = $script:ExternalCsp }))
        [int]$response.StatusCode | Should -Be 400
        $response.Body.Results | Should -BeLike '*TestUrl must be an https URL*'
        $script:SavedConfig | Should -BeNullOrEmpty
    }
    It 'refuses an enabled configuration with a URL missing' {
        $script:ExternalCsp.TestUrl = ''
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest ([PSCustomObject]@{ ExternalCSP = $script:ExternalCsp }))
        [int]$response.StatusCode | Should -Be 400
        $response.Body.Results | Should -BeLike '*TestUrl must be an https URL*'
    }
    It 'does not send the stored secret to a changed vendor URL' {
        $script:StoredConfig = @{ ExternalCSP = @{ Enabled = $true; APIKey = 'SentToKeyVault'; TestUrl = 'https://vendor.example/test'; CatalogUrl = 'https://vendor.example/catalog'; SubscriptionsUrl = 'https://vendor.example/subscriptions'; OrderUrl = 'https://vendor.example/orders'; QuantityUrl = 'https://vendor.example/quantity'; CancelUrl = 'https://vendor.example/cancel' } }
        $script:ExternalCsp.APIKey = 'SentToKeyVault'
        $script:ExternalCsp.OrderUrl = 'https://attacker.invalid/orders'
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest ([PSCustomObject]@{ ExternalCSP = $script:ExternalCsp }))
        [int]$response.StatusCode | Should -Be 400
        $response.Body.Results | Should -BeLike '*Enter a new ExternalCSP API key*'
        $script:SavedConfig | Should -BeNullOrEmpty
    }
    It 'saves an unchanged configuration without re-entering the secret' {
        $script:StoredConfig = @{ ExternalCSP = @{ Enabled = $true; APIKey = 'SentToKeyVault'; TestUrl = 'https://vendor.example/test'; CatalogUrl = 'https://vendor.example/catalog'; SubscriptionsUrl = 'https://vendor.example/subscriptions'; OrderUrl = 'https://vendor.example/orders'; QuantityUrl = 'https://vendor.example/quantity'; CancelUrl = 'https://vendor.example/cancel' } }
        $script:ExternalCsp.APIKey = 'SentToKeyVault'
        $script:ExternalCsp | Add-Member -NotePropertyName AuthHeaderName -NotePropertyValue 'x-vendor-key'
        $response = Invoke-ExecExtensionsConfig -Request (& $script:NewRequest ([PSCustomObject]@{ ExternalCSP = $script:ExternalCsp }))
        [int]$response.StatusCode | Should -Be 200
        $script:SavedConfig.ExternalCSP.AuthHeaderName | Should -Be 'x-vendor-key'
        $script:KeyWrites.Count | Should -Be 0
    }
}

Describe 'Passphrase and key settings are stored as secrets' {
    BeforeAll {
        function Remove-ExtensionAPIKey { param($Extension) $script:KeyRemovals.Add($Extension) }
    }
    BeforeEach {
        $script:KeyRemovals = [System.Collections.Generic.List[string]]::new()
        $script:SavedConfig = $null
        $script:StoredConfig = $null
        $script:ScheduleCalls = @()
        $script:InitCalls = [System.Collections.Generic.List[object]]::new()
        $script:KeyWrites = [System.Collections.Generic.List[string]]::new()
        $script:KeyValues.Clear()
        $script:Logs.Clear()
        $script:Save = {
            param($Body)
            Invoke-ExecExtensionsConfig -Request @{ Params = @{ CIPPEndpoint = 'ExecExtensionsConfig' }; Headers = @{ 'x-ms-original-url' = 'https://cipp.contoso.com/api/ExecExtensionsConfig' }; Body = [PSCustomObject]$Body } 6>&1
        }
    }

    It 'stores <_> in the key store and saves only the marker' -ForEach @('PWPush.DefaultPassphrase', 'Sherweb.SubscriptionKey', 'Gradient.VendorKey') {
        $Extension, $Field = $_ -split '\.'
        $Output = & $script:Save @{ $Extension = [PSCustomObject]@{ $Field = 'placeholder-value-1' } }

        $script:KeyValues["$Extension$Field"] | Should -Be 'placeholder-value-1'
        $script:SavedConfig.$Extension.$Field | Should -Be 'SentToKeyVault'
        $Output.Body.Results | Should -BeOfType [string]
        $Entry = $script:Logs | Where-Object Sev -EQ 'Info' | Select-Object -Last 1
        $Entry.LogData["$Extension.$Field"] | Should -Be 'new value entered'
        ($script:Logs | ConvertTo-Json -Depth 6) | Should -Not -Match 'placeholder-value-1'
        ($Output | Out-String) | Should -Not -Match 'placeholder-value-1'
    }

    It 'keeps every password field of the settings form out of the saved settings and the logbook' {
        $Extensions = Get-Content -LiteralPath "$PSScriptRoot/../../../frontend/src/data/Extensions.json" -Raw | ConvertFrom-Json
        # Pax8.clientId is an identifier shown masked, not a secret.
        $Names = @($Extensions.SettingOptions | Where-Object { $_.type -eq 'password' -and $_.name -ne 'Pax8.clientId' } | ForEach-Object name | Select-Object -Unique)
        $Names | Should -Contain 'Sherweb.SubscriptionKey'
        $Names | Should -Contain 'Gradient.VendorKey'
        foreach ($Name in $Names) {
            $Extension, $Field = $Name -split '\.'
            $script:Logs.Clear()
            $null = & $script:Save @{ $Extension = [PSCustomObject]@{ $Field = 'placeholder-value-1' } }

            $script:SavedConfig.$Extension.$Field | Should -Be 'SentToKeyVault' -Because $Name
            ($script:Logs | ConvertTo-Json -Depth 6) | Should -Not -Match 'placeholder-value-1' -Because $Name
        }
    }

    It 'logs only that a new value was entered when the save is <Name>' -ForEach @(
        @{ Name = 'refused'; Url = 'http://pwpush.contoso.com'; Status = 400; Sev = 'Warning' }
        @{ Name = 'accepted'; Url = 'https://pwpush.contoso.com'; Status = 200; Sev = 'Info' }
    ) {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; BaseUrl = ''; DefaultPassphrase = 'placeholder-value-1' } }
        $Output = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; BaseUrl = $Url; DefaultPassphrase = 'placeholder-value-2' } }

        @($Output)[-1].StatusCode | Should -Be $Status
        $Entry = $script:Logs | Where-Object Sev -EQ $Sev | Select-Object -Last 1
        $Entry.LogData['PWPush.DefaultPassphrase'] | Should -Be 'new value entered'
        ($script:Logs | ConvertTo-Json -Depth 6) | Should -Not -Match 'placeholder-value'
    }

    It 'moves a value saved before this change to the key store when the marker is posted' {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; DefaultPassphrase = 'placeholder-value-1' } }
        $null = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; DefaultPassphrase = 'SentToKeyVault' } }

        $script:KeyValues['PWPushDefaultPassphrase'] | Should -Be 'placeholder-value-1'
        $script:SavedConfig.PWPush.DefaultPassphrase | Should -Be 'SentToKeyVault'
        ($script:Logs | ConvertTo-Json -Depth 6) | Should -Not -Match 'placeholder-value-1'
    }

    It 'writes nothing to the key store when the stored marker is posted as <Name>' -ForEach @(
        @{ Name = 'the marker'; Posted = 'SentToKeyVault'; Removed = @() }
        @{ Name = 'blank'; Posted = ''; Removed = @('PWPushDefaultPassphrase') }
    ) {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; DefaultPassphrase = 'SentToKeyVault' } }
        $null = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; DefaultPassphrase = $Posted } }

        $script:KeyWrites.Count | Should -Be 0
        $script:SavedConfig.PWPush.DefaultPassphrase | Should -Be $Posted
        @($script:KeyRemovals) | Should -Be $Removed
    }

    It 'requires the default passphrase again when the PWPush address changes and the passphrase is <Name>' -ForEach @(
        @{ Name = 'left as saved'; Stored = 'SentToKeyVault' }
        @{ Name = 'still held in the settings from before this change'; Stored = 'placeholder-value-1' }
    ) {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; BaseUrl = 'https://pwpush.contoso.com'; DefaultPassphrase = $Stored } }
        $Output = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; BaseUrl = 'https://pwpush2.contoso.com'; DefaultPassphrase = 'SentToKeyVault' } }

        @($Output)[-1].StatusCode | Should -Be 400
        @($Output)[-1].Body.Results | Should -Match 'Enter the default passphrase again, or clear it'
        $script:SavedConfig | Should -BeNullOrEmpty
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'requires the default passphrase again when a self-hosted PWPush address is cleared' {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; BaseUrl = 'https://pwpush.contoso.com'; DefaultPassphrase = 'SentToKeyVault' } }
        $Output = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; BaseUrl = ''; DefaultPassphrase = 'SentToKeyVault' } }

        @($Output)[-1].StatusCode | Should -Be 400
        @($Output)[-1].Body.Results | Should -Match 'Enter the default passphrase again, or clear it'
        $script:SavedConfig | Should -BeNullOrEmpty
        $script:KeyWrites.Count | Should -Be 0
    }

    It 'requires the PWPush key again when a self-hosted address is cleared with bearer auth on' {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; BaseUrl = 'https://pwpush.contoso.com'; UseBearerAuth = $true; APIKey = 'SentToKeyVault' } }
        $Output = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; BaseUrl = ''; UseBearerAuth = $true; APIKey = 'SentToKeyVault' } }

        @($Output)[-1].StatusCode | Should -Be 400
        @($Output)[-1].Body.Results | Should -Match 'Enter a new PWPush API key'
        $script:SavedConfig | Should -BeNullOrEmpty
    }

    It 'still saves PWPush with no address of its own when nothing moved' {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; BaseUrl = ''; UseBearerAuth = $true; APIKey = 'SentToKeyVault'; DefaultPassphrase = 'SentToKeyVault' } }
        $Output = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; BaseUrl = ''; UseBearerAuth = $true; APIKey = 'SentToKeyVault'; DefaultPassphrase = 'SentToKeyVault' } }

        @($Output)[-1].StatusCode | Should -Be 200
    }

    It 'saves a changed PWPush address when the default passphrase is <Name>' -ForEach @(
        @{ Name = 'entered again'; Posted = 'placeholder-value-2'; Saved = 'SentToKeyVault'; Writes = @('PWPushDefaultPassphrase'); Removed = @() }
        @{ Name = 'cleared'; Posted = ''; Saved = ''; Writes = @(); Removed = @('PWPushDefaultPassphrase') }
    ) {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; BaseUrl = 'https://pwpush.contoso.com'; DefaultPassphrase = 'SentToKeyVault' } }
        $Output = & $script:Save @{ PWPush = [PSCustomObject]@{ Enabled = $true; BaseUrl = 'https://pwpush2.contoso.com'; DefaultPassphrase = $Posted } }

        @($Output)[-1].StatusCode | Should -Be 200
        $script:SavedConfig.PWPush.DefaultPassphrase | Should -Be $Saved
        @($script:KeyWrites) | Should -Be $Writes
        @($script:KeyRemovals) | Should -Be $Removed
    }
}
