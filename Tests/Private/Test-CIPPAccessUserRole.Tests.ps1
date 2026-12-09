BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CippTable { param($TableName) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Add-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function New-GraphGetRequest { param($uri, $NoAuthCheck, $AsApp) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Test-CIPPAccessUserRole.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Authentication/Get-CIPPAccessRole.ps1')

    function Select-CachedRoleRow {
        param($Filter)
        if ($Filter -notmatch "^PartitionKey eq 'AccessUser' and RowKey eq '(?<Name>(?:[^']|'')*)'(?: and Timestamp ge datetime'[^']+')?$") {
            throw 'The query condition specified in the request is invalid.'
        }
        $Name = $Matches.Name.Replace("''", "'")
        foreach ($Row in $script:Rows) { if ($Row.RowKey -ceq $Name) { $Row } }
    }

    function Get-PrincipalHeader {
        param($Name)
        $Json = @{ userDetails = $Name; userRoles = @('authenticated', 'anonymous') } | ConvertTo-Json -Compress
        @{ 'x-ms-client-principal' = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Json)) }
    }
}

Describe 'Role lookups by sign-in name' {
    BeforeEach {
        $script:CippUserRolesStorage = $null
        $script:Filters = [System.Collections.Generic.List[string]]::new()
        $script:Uris = [System.Collections.Generic.List[string]]::new()
        $script:Rows = @(
            [pscustomobject]@{ PartitionKey = 'AccessUser'; RowKey = 'user@example.com'; Role = '["admin","authenticated","anonymous"]' }
            [pscustomobject]@{ PartitionKey = 'AccessUser'; RowKey = "o'brien@example.com"; Role = '["editor","authenticated","anonymous"]' }
            [pscustomobject]@{ PartitionKey = 'AccessUser'; RowKey = "d'arcy.o'neil@example.com"; Role = '["readonly","authenticated","anonymous"]' }
        )
        $script:GroupMember = 'alex_fabrikam.com#EXT#@contoso.onmicrosoft.com'

        Mock Get-Date { [datetime]::new(2026, 1, 1, 12, 0, 0, [System.DateTimeKind]::Utc) }
        Mock Add-CIPPAzDataTableEntity { }
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -eq "PartitionKey eq 'AccessRoleGroups'") { return [pscustomobject]@{ RowKey = 'admin'; GroupId = 'group-1' } }
            if ($Filter -eq "PartitionKey eq 'CustomRoles'") { return }
            $script:Filters.Add($Filter)
            Select-CachedRoleRow -Filter $Filter
        }
        Mock New-GraphGetRequest {
            $script:Uris.Add($uri)
            if ([uri]::UnescapeDataString(([uri]$uri).AbsolutePath) -ne "/beta/users/$($script:GroupMember)/transitiveMemberOf") { throw 'Resource not found' }
            [pscustomobject]@{ '@odata.type' = '#microsoft.graph.group'; id = 'group-1' }
        }
    }

    Context 'Test-CIPPAccessUserRole' {
        It 'reads the cached roles of <Name>' -ForEach @(
            @{ Name = "o'brien@example.com"; Key = "o''brien@example.com"; Role = 'editor' }
            @{ Name = "d'arcy.o'neil@example.com"; Key = "d''arcy.o''neil@example.com"; Role = 'readonly' }
        ) {
            $User = [pscustomobject]@{ userDetails = $Name; userRoles = @('authenticated', 'anonymous') }

            $Result = Test-CIPPAccessUserRole -User $User 6>$null

            $script:Filters | Should -Be @("PartitionKey eq 'AccessUser' and RowKey eq '$Key' and Timestamp ge datetime'2026-01-01T11:45:00.000Z'")
            $Result.userRoles | Should -Be @($Role, 'authenticated', 'anonymous')
            Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        }

        It 'reads only the cached row of <Name>' -ForEach @(
            @{ Name = "o''brien@example.com" }
            @{ Name = "d''arcy.o''neil@example.com" }
        ) {
            $User = [pscustomobject]@{ userDetails = $Name; userRoles = @('authenticated', 'anonymous') }

            $Result = Test-CIPPAccessUserRole -User $User 6>$null

            $Result.userRoles | Should -Be @('authenticated', 'anonymous')
            $script:Filters | Should -Be @("PartitionKey eq 'AccessUser' and RowKey eq '$($Name.Replace("'", "''"))' and Timestamp ge datetime'2026-01-01T11:45:00.000Z'")
        }

        It 'reads back the roles it cached for a name with an apostrophe' {
            $script:GroupMember = "o'neil@example.com"
            Mock Add-CIPPAzDataTableEntity { $script:Rows = @($script:Rows; $Entity) }
            $User = [pscustomobject]@{ userDetails = $script:GroupMember; userRoles = @('authenticated', 'anonymous') }

            $First = Test-CIPPAccessUserRole -User $User 6>$null
            $Second = Test-CIPPAccessUserRole -User ([pscustomobject]@{ userDetails = $script:GroupMember; userRoles = @('authenticated', 'anonymous') }) 6>$null

            $First.userRoles | Should -Be @('admin', 'authenticated', 'anonymous')
            $Second.userRoles | Should -Be @('admin', 'authenticated', 'anonymous')
            Should -Invoke New-GraphGetRequest -Times 1 -Exactly
        }

        It 'keeps the group roles of a guest account' {
            $User = [pscustomobject]@{ userDetails = $script:GroupMember; userRoles = @('authenticated', 'anonymous') }

            $Result = Test-CIPPAccessUserRole -User $User 6>$null

            $script:Uris | Should -Be @('https://graph.microsoft.com/beta/users/alex_fabrikam.com%23EXT%23%40contoso.onmicrosoft.com/transitiveMemberOf')
            $Result.userRoles | Should -Be @('admin', 'authenticated', 'anonymous')
        }

        It 'looks up a name without special characters as before' {
            $script:GroupMember = 'new.user@example.com'
            $User = [pscustomobject]@{ userDetails = 'new.user@example.com'; userRoles = @('authenticated', 'anonymous') }

            $Result = Test-CIPPAccessUserRole -User $User 6>$null

            $script:Filters | Should -Be @("PartitionKey eq 'AccessUser' and RowKey eq 'new.user@example.com' and Timestamp ge datetime'2026-01-01T11:45:00.000Z'")
            [uri]::UnescapeDataString($script:Uris[0]) | Should -Be 'https://graph.microsoft.com/beta/users/new.user@example.com/transitiveMemberOf'
            $Result.userRoles | Should -Be @('admin', 'authenticated', 'anonymous')
        }
    }

    Context 'Get-CIPPAccessRole' {
        It 'reads the cached roles of a name with an apostrophe' {
            $Headers = Get-PrincipalHeader -Name "o'brien@example.com"

            { $script:Roles = @(Get-CIPPAccessRole -Headers $Headers) } | Should -Not -Throw

            $script:Filters | Should -Be @("PartitionKey eq 'AccessUser' and RowKey eq 'o''brien@example.com' and Timestamp ge datetime'2026-01-01T11:45:00.000Z'")
            $script:Roles | Should -Be @('editor', 'authenticated', 'anonymous')
        }

        It 'reads only the cached row of a name with several apostrophes' {
            $Roles = @(Get-CIPPAccessRole -Headers (Get-PrincipalHeader -Name "o''brien@example.com"))

            $Roles | Should -Be @('authenticated', 'anonymous')
            $script:Filters | Should -Be @("PartitionKey eq 'AccessUser' and RowKey eq 'o''''brien@example.com' and Timestamp ge datetime'2026-01-01T11:45:00.000Z'")
        }

        It 'looks up a name without special characters as before' {
            $Roles = @(Get-CIPPAccessRole -Headers (Get-PrincipalHeader -Name 'user@example.com'))

            $script:Filters | Should -Be @("PartitionKey eq 'AccessUser' and RowKey eq 'user@example.com' and Timestamp ge datetime'2026-01-01T11:45:00.000Z'")
            $Roles | Should -Be @('admin', 'authenticated', 'anonymous')
        }
    }
}
