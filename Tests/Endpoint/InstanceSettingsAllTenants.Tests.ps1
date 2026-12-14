# Settings actions that change CIPP for every tenant are for callers whose role reaches all tenants.
# Each case runs the endpoint as a caller limited to one tenant and as a caller with all tenants.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $HttpRoot = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions'

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Test-CIPPAccess { param($Request, [switch]$TenantList) }
    function Get-CIPPTable { @{} }
    function Get-Tenants { }
    function Get-CIPPPartnerTenantList { }
    function Write-LogMessage { }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$($Exception.Exception.Message)" } }
    function ConvertTo-CIPPODataFilterValue { param($Value) $Value }

    # Everything an endpoint does after its access check: each records its name and stops the run.
    $script:Calls = [System.Collections.Generic.List[string]]::new()
    $Downstream = @(
        'Get-CIPPAzDataTableEntity', 'Add-CIPPAzDataTableEntity', 'Add-AzDataTableEntity', 'Remove-AzDataTableEntity',
        'New-GraphPOSTRequest', 'New-GraphGetRequest', 'Invoke-RestMethod', 'Invoke-CIPPRestMethod', 'New-CIPPBackup',
        'New-CIPPAzServiceSAS', 'Get-CippKeyVaultName', 'Get-CippKeyVaultSecret', 'Set-CippKeyVaultSecret',
        'Test-CIPPAccessPermissions', 'Test-CIPPGDAPRelationships', 'Get-CIPPAuthentication', 'Add-CIPPScheduledTask',
        'Set-CIPPNotificationConfig', 'Get-CIPPSAMCredentials', 'Update-CIPPSAMSecret', 'Clear-CippTokenCache',
        'Start-UpdateTokensTimer', 'Get-CIPPSchemaExtensions', 'Remove-CIPPAzDataTableEntity', 'Register-CIPPExtensionScheduledTasks',
        'Get-AzDataTableEntity'
    )
    foreach ($Name in $Downstream) {
        Set-Item -Path "function:script:$Name" -Value ([scriptblock]::Create("`$script:Calls.Add('$Name'); throw 'stopped at $Name'"))
    }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Functions/Test-IsGuid.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Select-CippAllowedTenantData.ps1')
    foreach ($Endpoint in 'ExecExtensionsConfig', 'ExecCustomData', 'ExecRunBackup', 'ExecBackupReplicationConfig', 'ExecCippLogsSas', 'ExecAccessChecks', 'ExecCombinedSetup', 'ExecNotificationConfig', 'ExecCreateSAMApp', 'ExecSAMCredentials', 'ExecServicePrincipals', 'ExecExcludeTenant', 'ExecSetCIPPAutoBackup') {
        . (Get-ChildItem -Path $HttpRoot -Recurse -Filter "Invoke-$Endpoint.ps1" -File).FullName
    }

    function Invoke-Endpoint {
        param([string]$Endpoint, [hashtable]$Query = @{}, $Body)
        $Request = [pscustomobject]@{
            Params  = @{ CIPPEndpoint = $Endpoint }
            Headers = @{ 'x-ms-client-principal-name' = 'caller@example.com' }
            Query   = [pscustomobject]$Query
            Body    = if ($Body) { [pscustomobject]$Body }
        }
        try {
            & "Invoke-$Endpoint" -Request $Request -TriggerMetadata $null
        } catch {
            if ("$_" -notlike 'stopped at *') { throw }
        }
    }

    $script:SavedSecret = $env:ApplicationSecret
    $script:SavedAppId = $env:ApplicationID
    $env:ApplicationSecret = 'client-secret'
    $env:ApplicationID = $null
}

AfterAll {
    $env:ApplicationSecret = $script:SavedSecret
    $env:ApplicationID = $script:SavedAppId
}

Describe 'Instance-wide settings actions' {
    BeforeDiscovery {
        $KeyId = '22222222-2222-2222-2222-222222222222'
        $CustomData = @{ id = 'ext_a'; name = 'a'; type = 'String'; status = 'Available'; dataType = 'String'; targetObjects = @('User'); schemaExtension = @{ id = 'ext_a' }; Mapping = @{ name = 'a' } }
        $Cases = @(
            @{ Name = 'saving integration settings'; Endpoint = 'ExecExtensionsConfig'; Body = @{ PWPush = [pscustomobject]@{ BaseUrl = 'https://pwpush.example.com' } } }
            @{ Name = 'adding a schema extension'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'AddSchemaExtension' }; Body = $CustomData }
            @{ Name = 'deleting a schema extension'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'DeleteSchema' }; Body = $CustomData }
            @{ Name = 'adding a schema property'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'AddSchemaProperty' }; Body = $CustomData }
            @{ Name = 'changing a schema state'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'ChangeSchemaState' }; Body = $CustomData }
            @{ Name = 'adding a directory extension'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'AddDirectoryExtension' }; Body = $CustomData }
            @{ Name = 'deleting a directory extension'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'DeleteDirectoryExtension' }; Body = @{ id = $KeyId; name = 'a' } }
            @{ Name = 'saving a custom data mapping'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'AddEditMapping' }; Body = $CustomData }
            @{ Name = 'deleting a custom data mapping'; Endpoint = 'ExecCustomData'; Query = @{ Action = 'DeleteMapping' }; Body = $CustomData }
            @{ Name = 'creating a CIPP backup'; Endpoint = 'ExecRunBackup' }
            @{ Name = 'changing backup replication'; Endpoint = 'ExecBackupReplicationConfig'; Body = @{ BackupType = 'Core'; SASUrl = 'https://backup.example.com/container?sig=abc' } }
            @{ Name = 'switching the automatic CIPP backup on'; Endpoint = 'ExecSetCIPPAutoBackup'; Body = @{ Enabled = $true } }
            @{ Name = 'switching the automatic CIPP backup off'; Endpoint = 'ExecSetCIPPAutoBackup'; Body = @{ Enabled = $false } }
            @{ Name = 'generating a link to the logs'; Endpoint = 'ExecCippLogsSas' }
            @{ Name = 'reading the cached permissions check'; Endpoint = 'ExecAccessChecks'; Query = @{ Type = 'Permissions' } }
            @{ Name = 'running the permissions check'; Endpoint = 'ExecAccessChecks'; Query = @{ Type = 'Permissions'; SkipCache = $true } }
            @{ Name = 'running the permissions check from a request body'; Endpoint = 'ExecAccessChecks'; Body = @{ Type = 'Permissions'; SkipCache = $true } }
            @{ Name = 'reading the cached GDAP check'; Endpoint = 'ExecAccessChecks'; Query = @{ Type = 'GDAP' } }
            @{ Name = 'running the GDAP check'; Endpoint = 'ExecAccessChecks'; Query = @{ Type = 'GDAP'; SkipCache = $true } }
            @{ Name = 'switching certificate authentication in the setup wizard'; Endpoint = 'ExecCombinedSetup'; Body = @{ certificateAuth = $false } }
            @{ Name = 'downloading baselines in the setup wizard'; Endpoint = 'ExecCombinedSetup'; Body = @{ selectedBaselines = @(@{ label = 'repo'; value = 'repo' }); baselineOption = 'downloadBaselines' } }
            @{ Name = 'setting the alert address in the setup wizard'; Endpoint = 'ExecCombinedSetup'; Body = @{ selectedOption = 'AddTenant'; email = 'alerts@example.com' } }
            @{ Name = 'setting the alert webhook in the setup wizard'; Endpoint = 'ExecCombinedSetup'; Body = @{ webhook = 'https://hooks.example.com/a' } }
            @{ Name = 'entering credentials in the setup wizard'; Endpoint = 'ExecCombinedSetup'; Body = @{ selectedOption = 'Manual'; tenantId = $KeyId } }
            @{ Name = 'changing notification settings'; Endpoint = 'ExecNotificationConfig'; Body = @{ email = 'alerts@example.com' } }
            @{ Name = 'creating the CIPP application registration'; Endpoint = 'ExecCreateSAMApp'; Body = @{ access_token = 'token' } }
            @{ Name = 'rotating the CIPP-SAM secret'; Endpoint = 'ExecSAMCredentials'; Body = @{ Action = 'RotateSecret' } }
            @{ Name = 'revoking a CIPP-SAM credential'; Endpoint = 'ExecSAMCredentials'; Body = @{ Action = 'RevokeCredential'; keyId = $KeyId } }
            @{ Name = 'marking a CIPP-SAM credential as known'; Endpoint = 'ExecSAMCredentials'; Body = @{ Action = 'FlagCredential'; keyId = $KeyId; label = 'known' } }
            @{ Name = 'removing the known mark from a CIPP-SAM credential'; Endpoint = 'ExecSAMCredentials'; Body = @{ Action = 'UnflagCredential'; keyId = $KeyId } }
            @{ Name = 'clearing the token cache'; Endpoint = 'ExecSAMCredentials'; Body = @{ Action = 'ClearTokenCache' } }
            @{ Name = 'running the token update'; Endpoint = 'ExecSAMCredentials'; Body = @{ Action = 'RunTokenUpdate' } }
            @{ Name = 'creating a service principal in the partner tenant'; Endpoint = 'ExecServicePrincipals'; Query = @{ Action = 'Create'; AppId = $KeyId } }
        )
        $ListCases = @(
            @{ Name = 'a custom data write'; Endpoint = 'ExecCustomData'; Body = $CustomData + @{ Action = @('ListMappings', 'DeleteSchema') } }
            @{ Name = 'the permissions check'; Endpoint = 'ExecAccessChecks'; Body = @{ Type = @('Tenants', 'Permissions'); SkipCache = $true } }
            @{ Name = 'a CIPP-SAM credential change'; Endpoint = 'ExecSAMCredentials'; Body = @{ Action = @('Status', 'RotateSecret') } }
        )
    }

    BeforeEach {
        $script:Calls.Clear()
        $env:TenantID = '00000000-0000-0000-0000-000000000001'
    }

    It 'refuses <Name> named in a list for a caller limited to one tenant' -ForEach $ListCases {
        Mock Test-CIPPAccess { @('11111111-1111-1111-1111-111111111111') }
        $Response = Invoke-Endpoint -Endpoint $Endpoint -Body $Body
        $Response.StatusCode | Should -Be 403
        $script:Calls | Should -BeNullOrEmpty
    }

    It 'refuses <Name> for a caller limited to one tenant' -ForEach $Cases {
        Mock Test-CIPPAccess { @('11111111-1111-1111-1111-111111111111') }
        $Response = Invoke-Endpoint -Endpoint $Endpoint -Query ($Query ?? @{}) -Body $Body
        $Response.StatusCode | Should -Be 403
        $script:Calls | Should -BeNullOrEmpty
    }

    It 'answers the <_> check in the form the Permissions page shows' -ForEach 'Permissions', 'GDAP' {
        Mock Test-CIPPAccess { @('11111111-1111-1111-1111-111111111111') }
        (Invoke-Endpoint -Endpoint 'ExecAccessChecks' -Query @{ Type = $_ }).Body | Should -Be 'Access to this CIPP API endpoint is not allowed, the Permissions and GDAP checks require access to all tenants.'
    }

    It 'allows <Name> for a caller with all tenants' -ForEach $Cases {
        Mock Test-CIPPAccess { @('AllTenants') }
        $Response = Invoke-Endpoint -Endpoint $Endpoint -Query ($Query ?? @{}) -Body $Body
        $Response.StatusCode | Should -Not -Be 403
        $script:Calls.Count | Should -BeGreaterThan 0
    }
}

Describe 'Actions a caller limited to one tenant keeps' {
    BeforeEach {
        $script:Calls.Clear()
        $env:TenantID = '00000000-0000-0000-0000-000000000001'
        Mock Test-CIPPAccess { @('11111111-1111-1111-1111-111111111111') }
        Mock Get-CIPPAzDataTableEntity { }
    }

    It 'lists service principals' {
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'x' } }
        (Invoke-Endpoint -Endpoint 'ExecServicePrincipals').StatusCode | Should -Be 200
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
    }

    It 'gets one service principal' {
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'x' } }
        (Invoke-Endpoint -Endpoint 'ExecServicePrincipals' -Query @{ Id = '22222222-2222-2222-2222-222222222222' }).StatusCode | Should -Be 200
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
    }

    It 'finishes the setup wizard after adding a tenant' {
        Mock Get-CIPPAuthentication { }
        $Response = Invoke-Endpoint -Endpoint 'ExecCombinedSetup' -Body @{ selectedOption = 'AddTenant'; tenantType = 'GDAP'; GDAPInviteAccepted = $true }
        $Response.StatusCode | Should -Be 200
        $Response.Body | Should -Contain 'Setup is now complete. You may navigate away from this page and start using CIPP.'
    }

    It 'reads the tenant access checks' {
        (Invoke-Endpoint -Endpoint 'ExecAccessChecks' -Query @{ Type = 'Tenants' }).StatusCode | Should -Be 200
    }

    It 'reads the CIPP-SAM credential status' {
        (Invoke-Endpoint -Endpoint 'ExecSAMCredentials').StatusCode | Should -Be 200
    }

    It 'reads the backup replication settings' {
        (Invoke-Endpoint -Endpoint 'ExecBackupReplicationConfig' -Query @{ List = $true }).StatusCode | Should -Be 200
    }

    It 'lists schema extensions' {
        Mock Get-CIPPSchemaExtensions { }
        (Invoke-Endpoint -Endpoint 'ExecCustomData' -Query @{ Action = 'ListSchemaExtensions' }).StatusCode | Should -Not -Be 403
    }
}

Describe 'ExecExcludeTenant lists' {
    BeforeEach {
        Mock Get-Tenants { [pscustomobject]@{ customerId = 'id-a'; defaultDomainName = 'a.example.com' } }
        Mock Get-CIPPAzDataTableEntity {
            [pscustomobject]@{ customerId = 'id-b'; displayName = 'B'; Excluded = $true }
            [pscustomobject]@{ customerId = 'id-a'; displayName = 'A'; Excluded = $true }
            [pscustomobject]@{ customerId = 'id-c'; displayName = 'C'; Excluded = $true }
        }
    }
    AfterEach { $script:CippAllowedTenantsStorage = $null }

    It 'returns only the caller''s tenants for <_>' -ForEach 'List', 'ListAll' {
        $script:CippAllowedTenantsStorage = [pscustomobject]@{ Value = @('id-a') }
        $Response = Invoke-Endpoint -Endpoint 'ExecExcludeTenant' -Query @{ $_ = $true }
        $Response.StatusCode | Should -Be 200
        @($Response.Body.customerId) | Should -Be @('id-a')
    }

    It 'returns every tenant for <_> to a caller with all tenants' -ForEach 'List', 'ListAll' {
        $Response = Invoke-Endpoint -Endpoint 'ExecExcludeTenant' -Query @{ $_ = $true }
        @($Response.Body.customerId | Sort-Object) | Should -Be @('id-a', 'id-b', 'id-c')
    }
}
