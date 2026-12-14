# Get-CIPPAccessRole answers the role checks made inside endpoints. It is loaded here with the real role lookup,
# Test-CIPPAccess and the checks that call it in one module, as CIPPCore holds them, so the lookup's module state is
# the module's own. The table stub applies a Timestamp filter the way table storage does.

BeforeAll {
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $null = New-Module -Name AccessRoleProbe -ArgumentList $BackendRoot -ScriptBlock {
        param($BackendRoot)
        class HttpResponseContext { [object]$StatusCode; [object]$Body }

        $script:Store = @{}
        $script:CIPPFunctionPermissions = @{ 'Invoke-ExecApiClient' = @{ Role = 'CIPP.Extension.ReadWrite'; Functionality = 'Entrypoint' } }
        $script:CIPPBaseRoles = Get-Content -Raw (Join-Path $BackendRoot 'Config/cipp-roles.json') | ConvertFrom-Json

        function Get-CippTable { param($TableName) @{ TableName = $TableName } }
        function Get-CIPPAzDataTableEntity {
            param($TableName, $Filter)
            $script:Store.Reads++
            switch ($TableName) {
                'cacheAccessUserRoles' {
                    $Row = $script:Store.RoleRow
                    if (-not $Row -or $Filter -notmatch "RowKey eq '$([regex]::Escape($Row.RowKey))'") { return }
                    if ($Filter -match "Timestamp ge datetime'([^']+)'" -and $Row.Timestamp -lt [datetimeoffset]$Matches[1]) { return }
                    $Row
                }
                'AccessRoleGroups' { [pscustomobject]@{ RowKey = 'editor'; GroupId = 'group-editor' } }
                'JITAdminRequests' { $script:Store.JitRow }
                'Extensionsconfig' { [pscustomobject]@{ config = $script:Store.ExtensionConfig } }
            }
        }
        function Add-CIPPAzDataTableEntity {
            param($TableName, $Entity, [switch]$Force)
            if ($TableName -eq 'cacheAccessUserRoles') { $script:Store.RoleRow = [pscustomobject]@{ RowKey = $Entity.RowKey; Role = $Entity.Role; Timestamp = [datetimeoffset]::UtcNow } }
        }
        function Update-AzDataTableEntity { param($TableName, $Entity) $script:Store.Updates++ }
        function New-GraphGetRequest { param($uri, $NoAuthCheck, $AsApp) $script:Store.GraphCalls++; $script:Store.Memberships }
        function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
        function Get-CippException { param($Exception) @{ NormalizedError = $Exception.Exception.Message } }
        function Get-CippApiClient { param($AppId) $script:Store.ApiClient }
        function Get-CIPPRoleIPRanges { param($Roles) 'Any' }
        function Get-CippAccessScopeRule { param($Role) }
        function Get-CIPPRolePermissions { param($RoleName) }
        function Get-CippAllowedPermissions { param($UserRoles) if ($UserRoles -contains 'superadmin') { 'A.ReadWrite', 'CIPP.SuperAdmin.ReadWrite' } else { 'A.ReadWrite' } }
        function Send-CIPPJITAdminApprovalNotification { param($ApprovalRequest, $Status, $Note, $Results) }
        function Invoke-ExecJITAdmin { param($Request, $TriggerMetadata) [pscustomobject]@{ StatusCode = [HttpStatusCode]::OK; Body = @{ Results = @('Queued') } } }
        function Get-CIPPFeatureFlag { param($Id) [pscustomobject]@{ Enabled = $true } }
        function Get-SherwebAuthentication { }
        function Get-SherwebCurrentSubscription { param($CustomerId, $SKU) }
        function Invoke-RestMethod { param($Uri, $Method, $Headers, $Body, $ContentType) throw 'vendor call' }

        foreach ($Name in 'Get-CIPPAccessRole', 'Test-CIPPAccessUserRole', 'ConvertTo-CIPPODataFilterValue', 'Resolve-CippImpersonation', 'Initialize-CippRequestContext', 'Test-CIPPAccess', 'Find-CippBaseRole', 'Invoke-ExecJITAdminRequestDecision', 'Set-SherwebSubscription', 'Remove-SherwebSubscription', 'Invoke-ExternalCSPRequest') {
            . (Get-ChildItem -Path (Join-Path $BackendRoot 'Modules') -Recurse -Filter "$Name.ps1" | Select-Object -First 1).FullName
        }

        function Reset-AccessRoleProbe {
            param([switch]$InRequest)
            $script:Store.Clear()
            $script:Store.Reads = 0
            $script:Store.GraphCalls = 0
            $script:Store.Updates = 0
            $script:CippUserRolesStorage = $null
            if ($InRequest) { Initialize-CippRequestContext }
            $script:Store
        }
        function Get-RouterRole {
            param($Request)
            try { $null = Test-CIPPAccess -Request $Request -TenantList } catch { Write-Verbose $_.Exception.Message }
            @($script:CippAccessUserContext.Roles)
        }
        Export-ModuleMember -Function *
    }

    function New-RoleRequest {
        param([string[]]$Roles, [string]$Impersonate, [string]$UserDetails = 'tech@msp.com', $Body)
        $Principal = @{ identityProvider = 'aad'; userId = 'id-1'; userDetails = $UserDetails; userRoles = @($Roles) } | ConvertTo-Json -Compress
        $Headers = @{ 'x-ms-client-principal' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Principal)) }
        if ($Impersonate) { $Headers['x-cipp-impersonate-role'] = $Impersonate }
        [pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecApiClient' }; Headers = $Headers; Query = @{}; Body = $Body }
    }

    function Set-RoleRow {
        param([string[]]$Roles, [int]$AgeMinutes)
        $script:Store.RoleRow = [pscustomobject]@{
            PartitionKey = 'AccessUser'
            RowKey       = 'tech@msp.com'
            Role         = ConvertTo-Json -Compress -InputObject @($Roles)
            Timestamp    = [datetimeoffset]::UtcNow.AddMinutes(-$AgeMinutes)
        }
    }

    $script:EditorGroup = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.group'; id = 'group-editor' }
}

AfterAll {
    Remove-Module AccessRoleProbe -Force -ErrorAction SilentlyContinue
}

Describe 'Get-CIPPAccessRole' {
    BeforeEach {
        $script:Store = Reset-AccessRoleProbe
    }

    Context 'roles carried on the request' {
        It 'returns them without reading the role cache' {
            Get-CIPPAccessRole -Request (New-RoleRequest -Roles 'authenticated', 'anonymous', 'editor') | Should -Be 'authenticated', 'anonymous', 'editor'
            $script:Store.Reads | Should -Be 0
            $script:Store.GraphCalls | Should -Be 0
        }

        It 'leaves out a role held only by a cache row <_> minutes old' -ForEach 1, 16 {
            Set-RoleRow -Roles 'superadmin', 'authenticated', 'anonymous' -AgeMinutes $_
            Get-CIPPAccessRole -Request (New-RoleRequest -Roles 'authenticated', 'anonymous', 'editor') | Should -Be 'authenticated', 'anonymous', 'editor'
        }
    }

    Context 'roles that come from group membership' {
        It 'uses a cache row inside the role cache time' {
            Set-RoleRow -Roles 'editor', 'authenticated', 'anonymous' -AgeMinutes 1
            Get-CIPPAccessRole -Request (New-RoleRequest -Roles 'authenticated', 'anonymous') | Should -Contain 'editor'
            $script:Store.GraphCalls | Should -Be 0
        }

        It 'looks membership up again once the cache row is older than the role cache time' {
            Set-RoleRow -Roles 'superadmin', 'authenticated', 'anonymous' -AgeMinutes 16
            $script:Store.Memberships = $script:EditorGroup
            $Roles = Get-CIPPAccessRole -Request (New-RoleRequest -Roles 'authenticated', 'anonymous')
            $Roles | Should -Contain 'editor'
            $Roles | Should -Not -Contain 'superadmin'
            $script:Store.GraphCalls | Should -Be 1
        }

        It 'reuses the lookup Test-CIPPAccess made earlier in the request' {
            $script:Store = Reset-AccessRoleProbe -InRequest
            $script:Store.Memberships = $script:EditorGroup
            $Request = New-RoleRequest -Roles 'authenticated', 'anonymous'
            Get-RouterRole -Request $Request | Should -Be 'editor'
            $Reads = $script:Store.Reads
            Get-CIPPAccessRole -Request $Request | Should -Contain 'editor'
            $script:Store.Reads | Should -Be $Reads
            $script:Store.GraphCalls | Should -Be 1
        }
    }

    Context 'compared with Test-CIPPAccess' {
        It 'gives the roles Test-CIPPAccess grants for <Name>' -ForEach @(
            @{ Name = 'roles on the request and an old cache row'; Roles = 'authenticated', 'anonymous', 'editor'; RowRoles = 'superadmin', 'authenticated', 'anonymous'; Age = 16; Granted = 'editor' }
            @{ Name = 'roles on the request and a recent cache row'; Roles = 'authenticated', 'anonymous', 'editor'; RowRoles = 'superadmin', 'authenticated', 'anonymous'; Age = 1; Granted = 'editor' }
            @{ Name = 'group roles in a recent cache row'; Roles = 'authenticated', 'anonymous'; RowRoles = 'editor', 'authenticated', 'anonymous'; Age = 1; Granted = 'editor' }
            @{ Name = 'group membership that still maps to a role after the cache row aged out'; Roles = 'authenticated', 'anonymous'; RowRoles = 'superadmin', 'authenticated', 'anonymous'; Age = 16; Member = $true; Granted = 'editor' }
            @{ Name = 'group membership that has ended after the cache row aged out'; Roles = 'authenticated', 'anonymous'; RowRoles = 'superadmin', 'authenticated', 'anonymous'; Age = 16; Granted = '' }
            @{ Name = 'an impersonated role'; Roles = 'authenticated', 'anonymous', 'superadmin'; Impersonate = 'editor'; Granted = 'editor' }
        ) {
            if ($RowRoles) { Set-RoleRow -Roles $RowRoles -AgeMinutes $Age }
            if ($Member) { $script:Store.Memberships = $script:EditorGroup }
            $Request = New-RoleRequest -Roles $Roles -Impersonate $Impersonate
            (Get-RouterRole -Request $Request) -join ',' | Should -Be $Granted
            @(Get-CIPPAccessRole -Request $Request).Where({ $_ -notin 'authenticated', 'anonymous' }) -join ',' | Should -Be $Granted
        }
    }

    Context 'callers whose answer stays the same' {
        It 'returns no roles for an API client principal' {
            @(Get-CIPPAccessRole -Request (New-RoleRequest -Roles @() -UserDetails '11111111-1111-1111-1111-111111111111')).Count | Should -Be 0
        }

        It 'resolves the stored headers of a scheduled task outside a request' {
            $Stored = (New-RoleRequest -Roles 'authenticated', 'anonymous', 'licence-buyers').Headers | ConvertTo-Json | ConvertFrom-Json
            Get-CIPPAccessRole -Headers $Stored | Should -Contain 'licence-buyers'
        }

        It 'returns nothing when there is no principal' {
            @(Get-CIPPAccessRole -Headers @{}).Count | Should -Be 0
        }
    }
}

Describe 'Role checks inside endpoints' {
    BeforeEach {
        $script:Store = Reset-AccessRoleProbe
        $script:Ended = New-RoleRequest -Roles 'authenticated', 'anonymous', 'editor'
    }

    Context 'JIT approval' {
        BeforeEach {
            $script:Store.JitRow = [pscustomobject]@{
                PartitionKey = 'JITAdminRequest'; RowKey = '11111111-1111-1111-1111-111111111111'; ETag = '1'; State = 'Pending'; Tenant = 'contoso.com'
                RequestedBy = 'other@msp.com'; ApproverRoles = '["superadmin"]'; RequiredApprovals = 2; Decisions = '[]'
            }
            $script:Decision = [pscustomobject]@{ tenantFilter = 'contoso.com'; RequestId = '11111111-1111-1111-1111-111111111111'; Decision = 'Approve' }
        }

        It 'refuses a caller whose approver role is only in an old cache row' {
            Set-RoleRow -Roles 'superadmin', 'authenticated', 'anonymous' -AgeMinutes 16
            $script:Ended.Body = $script:Decision
            (Invoke-ExecJITAdminRequestDecision -Request $script:Ended -TriggerMetadata $null).StatusCode | Should -Be 403
            $script:Store.Updates | Should -Be 0
        }

        It 'accepts a caller who holds the approver role' {
            $Response = Invoke-ExecJITAdminRequestDecision -Request (New-RoleRequest -Roles 'authenticated', 'anonymous', 'superadmin' -Body $script:Decision) -TriggerMetadata $null
            $Response.StatusCode | Should -Be 200
            $script:Store.Updates | Should -Be 1
        }
    }

    Context 'licence purchase from stored headers: <Name>' -ForEach @(
        @{ Name = 'Set-SherwebSubscription'; Call = { param($Headers) Set-SherwebSubscription -SKU 'A' -Add 1 -Headers $Headers }; PastTheCheck = '*No existing subscription*' }
        @{ Name = 'Remove-SherwebSubscription'; Call = { param($Headers) Remove-SherwebSubscription -SubscriptionIds 'sub-1' -Headers $Headers }; PastTheCheck = '*vendor call*' }
        @{ Name = 'Invoke-ExternalCSPRequest'; Call = { param($Headers) Invoke-ExternalCSPRequest -Action Order -TenantFilter 'contoso.com' -Headers $Headers }; PastTheCheck = '*URL is not configured*' }
    ) {
        BeforeEach {
            $Allowed = @{ AllowedCustomRoles = @{ value = @('licence-buyers') } }
            $script:Store.ExtensionConfig = @{ Sherweb = $Allowed; ExternalCSP = $Allowed } | ConvertTo-Json -Depth 5
        }

        It 'refuses a caller whose allowed role is only in an old cache row' {
            Set-RoleRow -Roles 'licence-buyers', 'authenticated', 'anonymous' -AgeMinutes 16
            $Stored = $script:Ended.Headers | ConvertTo-Json | ConvertFrom-Json
            { & $Call $Stored } | Should -Throw '*not allowed to modify*'
        }

        It 'accepts a caller who holds the allowed role' {
            $Stored = (New-RoleRequest -Roles 'authenticated', 'anonymous', 'licence-buyers').Headers | ConvertTo-Json | ConvertFrom-Json
            { & $Call $Stored } | Should -Throw $PastTheCheck
        }
    }
}
