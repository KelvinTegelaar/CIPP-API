# Pester tests for the AllTenants branch of Invoke-ListConditionalAccessPolicies
# Validates the manualPagination contract over the cacheCAPolicies table, the queue
# fallback on a cold cache (and its suppression mid-walk), and the legacy unpaged path.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    # Rows-exist path returns a raw-JSON string Body; queue/cold paths return an object.
    function ConvertFrom-ResponseBody {
        param($Response)
        if ($Response.Body -is [string]) { return ($Response.Body | ConvertFrom-Json) }
        return $Response.Body
    }

    # Stub every CIPP helper the exercised paths call so Pester's Mock has a command to replace.
    function Get-CIPPTable { param($TableName) }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $Property, $First) }
    function Get-CIPPPagedTableRows { param($Table, $PartitionKeys, $RowKeyGe, $RowKeyLt, $ExtraFilterClauses, $PageSize, $MaxQueries, $ContinuationToken) }
    function Get-CIPPQueueData { param($Reference) }
    function New-CippQueueEntry { param($Name, $Link, $Reference, $TotalTasks) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function New-GraphBulkRequest { param($Requests, $tenantid, $asapp) }
    function New-GraphPOSTRequest { param($uri, $tenantid, $AsApp, $body) }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields, $Id) }
    function Write-LogMessage { param($API, $tenant, $message, $sev) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPReportPage.ps1')
    # Real passthrough, not a Mock: the endpoint pipes rows into it, and pipeline binding
    # inside Pester mock bodies is unreliable.
    function Select-CippAllowedTenantData { param([Parameter(ValueFromPipeline)]$Row, $TenantProperty) process { $Row } }

    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Conditional/Invoke-ListConditionalAccessPolicies.ps1'
    # The response stub is declared inside the endpoint script so the type binds at parse time;
    # looked up at run time it can resolve to another test file's stub that has no ContentType.
    $ResponseStub = 'class HttpResponseContext { [int]$StatusCode; [object]$Body; [object]$ContentType }'
    $EndpointScript = [ScriptBlock]::Create("using namespace System.Net`n$ResponseStub`n" + (Get-Content -LiteralPath $EndpointPath -Raw))
    . $EndpointScript

    function New-CaRequest {
        param([hashtable]$Query = @{})
        $Merged = @{ tenantFilter = 'AllTenants' }
        foreach ($Key in $Query.Keys) { $Merged[$Key] = $Query[$Key] }
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ListConditionalAccessPolicies' }
            Headers = @{ Authorization = 'token' }
            Query   = [pscustomobject]$Merged
        }
    }

    function New-CacheRow {
        param([string]$Tenant, [string]$Id)
        [PSCustomObject]@{
            PartitionKey = 'CAPolicy'
            RowKey       = [guid]::NewGuid().ToString()
            Tenant       = $Tenant
            Timestamp    = (Get-Date)
            Policy       = (@{ id = $Id; displayName = "Policy $Id"; Tenant = $Tenant } | ConvertTo-Json -Compress)
        }
    }
}

Describe 'Invoke-ListConditionalAccessPolicies AllTenants' {
    BeforeEach {
        Mock -CommandName Get-CIPPTable -MockWith { @{ Context = 'fake' } }
        Mock -CommandName Get-CIPPQueueData -MockWith { $null }
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { @() }
        Mock -CommandName Get-CIPPPagedTableRows -MockWith { [PSCustomObject]@{ Rows = @(); NextToken = $null } }
        Mock -CommandName New-CippQueueEntry -MockWith { @{ RowKey = 'queue-1' } }
        Mock -CommandName Start-CIPPOrchestrator -MockWith { 'instance-1' }
        Mock -CommandName Get-Tenants -MockWith { @([PSCustomObject]@{ defaultDomainName = 'a.com' }) }
    }

    It 'serves a paged { Results, Metadata } page with nextLink and clamps PageSize' {
        Mock -CommandName Get-CIPPPagedTableRows -MockWith {
            [PSCustomObject]@{
                Rows      = @((New-CacheRow 'a.com' 'p1'), (New-CacheRow 'b.com' 'p2'))
                NextToken = 'CAPolicy|some-guid'
            }
        }

        $response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ manualPagination = 'true'; PageSize = '10' }) -TriggerMetadata $null

        $response.StatusCode | Should -Be 200
        $response.ContentType | Should -Be 'application/json'
        $response.Body | Should -BeOfType [string]
        $body = ConvertFrom-ResponseBody $response
        $body.Results | Should -HaveCount 2
        $body.Results.id | Should -Contain 'p1'
        $body.Metadata.nextLink | Should -Be 'CAPolicy|some-guid'
        Should -Invoke Get-CIPPPagedTableRows -Times 1 -ParameterFilter {
            ($PartitionKeys -join ',') -eq 'CAPolicy' -and $PageSize -eq 250 -and
            ($ExtraFilterClauses -join '') -like 'Timestamp ge datetime*'
        }
        Should -Invoke Start-CIPPOrchestrator -Times 0
    }

    It 'stitches the cached Policy blob verbatim without a parse round-trip' {
        $rowA = New-CacheRow 'a.com' 'p1'
        Mock -CommandName Get-CIPPPagedTableRows -MockWith {
            [PSCustomObject]@{ Rows = @($rowA); NextToken = $null }
        }.GetNewClosure()

        $response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ manualPagination = 'true' }) -TriggerMetadata $null

        # Exact stored blob bytes must appear verbatim; a parse + re-serialize would restyle them.
        $response.Body | Should -BeLike ('*' + $rowA.Policy + '*')
        $body = ConvertFrom-ResponseBody $response
        $body.Results.id | Should -Be 'p1'
    }

    It 'omits nextLink on the final page' {
        Mock -CommandName Get-CIPPPagedTableRows -MockWith {
            [PSCustomObject]@{ Rows = @((New-CacheRow 'a.com' 'p1')); NextToken = $null }
        }

        $response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ manualPagination = 'true' }) -TriggerMetadata $null

        $body = ConvertFrom-ResponseBody $response
        $body.Results | Should -HaveCount 1
        $body.Metadata.nextLink | Should -BeNullOrEmpty
        Should -Invoke Get-CIPPPagedTableRows -Times 1 -ParameterFilter { $PageSize -eq 5000 }
    }

    It 'queues the fan-out on a cold cache first page' {
        $response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ manualPagination = 'true' }) -TriggerMetadata $null

        $response.Body.Metadata.QueueMessage | Should -Match 'Loading data'
        @($response.Body.Results) | Should -HaveCount 0
        Should -Invoke Start-CIPPOrchestrator -Times 1
    }

    It 'does not re-queue when an empty page arrives mid-walk' {
        $response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ manualPagination = 'true'; nextLink = 'CAPolicy|stale' }) -TriggerMetadata $null

        $body = ConvertFrom-ResponseBody $response
        @($body.Results) | Should -HaveCount 0
        Should -Invoke Start-CIPPOrchestrator -Times 0
        Should -Invoke New-CippQueueEntry -Times 0
    }

    It 'keeps the legacy unpaged full fetch without manualPagination' {
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith {
            @((New-CacheRow 'a.com' 'p1'), (New-CacheRow 'b.com' 'p2'), (New-CacheRow 'c.com' 'p3'))
        }

        $response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest) -TriggerMetadata $null

        $body = ConvertFrom-ResponseBody $response
        $body.Results | Should -HaveCount 3
        $body.Metadata.nextLink | Should -BeNullOrEmpty
        Should -Invoke Get-CIPPPagedTableRows -Times 0
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1
    }
}

Describe 'Invoke-ListConditionalAccessPolicies single tenant' {
    BeforeEach {
        $Request = New-CaRequest -Query @{ tenantFilter = 'contoso.onmicrosoft.com' }
    }

    It 'returns 500 with the Graph message when the policies read fails' {
        Mock -CommandName New-GraphBulkRequest -MockWith {
            @(
                @{ id = 'policies'; status = 403; body = @{ error = @{ message = 'Insufficient privileges' } } }
                @{ id = 'users'; status = 200; body = @{ value = @() } }
            )
        }

        $response = Invoke-ListConditionalAccessPolicies -Request $Request -TriggerMetadata $null

        $response.StatusCode | Should -Be 500
        $response.Body | Should -Be 'Insufficient privileges'
    }

    It 'returns 500 when the bulk request throws' {
        Mock -CommandName New-GraphBulkRequest -MockWith { throw 'Graph batch failed' }

        $response = Invoke-ListConditionalAccessPolicies -Request $Request -TriggerMetadata $null

        $response.StatusCode | Should -Be 500
        $response.Body | Should -Be 'Graph batch failed'
    }

    It 'returns 500 when the tenant is refused' {
        $ErrorActionPreference = 'Continue'
        function New-GraphBulkRequest { [CmdletBinding()] param($Requests, $tenantid, $asapp) Write-Error 'Graph bulk request denied' }

        $response = Invoke-ListConditionalAccessPolicies -Request $Request -TriggerMetadata $null

        $response.StatusCode | Should -Be 500
        $response.Body | Should -Be 'Graph bulk request denied'
    }

    It 'returns 200 and no rows when the tenant has no policies' {
        Mock -CommandName New-GraphBulkRequest -MockWith {
            @(@{ id = 'policies'; status = 200; body = @{ value = @() } })
        }

        $response = Invoke-ListConditionalAccessPolicies -Request $Request -TriggerMetadata $null

        $response.StatusCode | Should -Be 200
        @($response.Body.Results) | Should -HaveCount 0
    }

    It 'shows every named location of a policy by its display name' {
        Mock -CommandName New-GraphBulkRequest -MockWith {
            @(
                @{ id = 'policies'; status = 200; body = @{ value = @(
                            @{
                                id          = 'p1'
                                displayName = 'CA100'
                                conditions  = @{ locations = @{
                                        includeLocations = @('All')
                                        excludeLocations = @('AllTrusted', '11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222')
                                    }
                                }
                            }
                        )
                    }
                }
                @{ id = 'namedLocations'; status = 200; body = @{ value = @(
                            @{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'Head Office' }
                            @{ id = '22222222-2222-2222-2222-222222222222'; displayName = 'CT-CA-Anthropic' }
                        )
                    }
                }
            )
        }

        $response = Invoke-ListConditionalAccessPolicies -Request $Request -TriggerMetadata $null

        $response.StatusCode | Should -Be 200
        $response.Body.Results[0].includeLocations | Should -Be 'All'
        $response.Body.Results[0].excludeLocations | Should -Be 'AllTrusted,Head Office,CT-CA-Anthropic'
    }

    It 'names only the users and groups the policies reference, with one lookup and no tenant-wide read' {
        $UserId = '33333333-3333-3333-3333-333333333333'
        $GroupId = '44444444-4444-4444-4444-444444444444'
        $GoneGroupId = '55555555-5555-5555-5555-555555555555'
        Mock -CommandName New-GraphBulkRequest -MockWith {
            @(
                @{ id = 'policies'; status = 200; body = @{ value = @(
                            @{
                                id            = 'p1'
                                displayName   = 'CA200'
                                conditions    = @{
                                    users        = @{
                                        includeUsers  = @($UserId)
                                        excludeUsers  = @('GuestsOrExternalUsers')
                                        includeGroups = @($GroupId, $GoneGroupId)
                                        excludeGroups = @()
                                        includeRoles  = @('62e90394-69f5-4237-9190-012177145e10', 'aaaaaaaa-0000-0000-0000-000000000000')
                                    }
                                    applications = @{ includeApplications = @('00000002-0000-0ff1-ce00-000000000000', 'Office365', 'bbbbbbbb-0000-0000-0000-000000000000') }
                                }
                            }
                        )
                    }
                }
                @{ id = 'roleDefinitions'; status = 200; body = @{ value = @(@{ id = '62e90394-69f5-4237-9190-012177145e10'; displayName = 'Global Administrator' }) } }
                @{ id = 'servicePrincipals'; status = 200; body = @{ value = @(@{ appId = '00000002-0000-0ff1-ce00-000000000000'; displayName = 'Office 365 Exchange Online' }) } }
                @{ id = 'applications'; status = 200; body = @{ value = @(@{ appId = 'bbbbbbbb-0000-0000-0000-000000000000'; displayName = 'Line of business app' }) } }
            )
        }
        Mock -CommandName New-GraphPOSTRequest -MockWith {
            [pscustomobject]@{ value = @(
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.user'; id = $UserId; displayName = 'Ann Admin' }
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.group'; id = $GroupId; displayName = 'Break Glass' }
                ) }
        } -ParameterFilter { $uri -like '*/directoryObjects/getByIds*' }

        $Response = Invoke-ListConditionalAccessPolicies -Request $Request -TriggerMetadata $null
        $Row = $Response.Body.Results[0]

        $Row.includeUsers | Should -Be ("Ann Admin" | Out-String)
        $Row.excludeUsers | Should -Be ('GuestsOrExternalUsers' | Out-String)
        $Row.includeGroups | Should -Be (@('Break Glass', 'No Data') | Out-String)
        $Row.includeRoles | Should -Be (@('Global Administrator', 'aaaaaaaa-0000-0000-0000-000000000000') | Out-String)
        $Row.includeApplications | Should -Be 'Office 365 Exchange Online,,Line of business app'
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $Ids = ($body | ConvertFrom-Json).ids
            $Ids.Count -eq 3 -and $UserId -in $Ids -and $GroupId -in $Ids -and $GoneGroupId -in $Ids
        }
        Should -Invoke New-GraphBulkRequest -Times 1 -Exactly -ParameterFilter { -not @($Requests).Where({ $_.id -in 'users', 'groups' }) }
    }
}

Describe 'Invoke-ListConditionalAccessPolicies from the reporting database' {
    BeforeAll {
        $script:Policy = [pscustomobject]@{
            id          = 'p1'
            displayName = 'CA300'
            conditions  = [pscustomobject]@{
                users        = [pscustomobject]@{ includeUsers = @('33333333-3333-3333-3333-333333333333'); includeGroups = @('44444444-4444-4444-4444-444444444444', '55555555-5555-5555-5555-555555555555'); includeRoles = @('62e90394-69f5-4237-9190-012177145e10') }
                applications = [pscustomobject]@{ includeApplications = @('00000002-0000-0ff1-ce00-000000000000', 'Office365') }
                locations    = [pscustomobject]@{ includeLocations = @('All'); excludeLocations = @('11111111-1111-1111-1111-111111111111') }
            }
        }
        $script:CachedRows = @{
            Users            = @([pscustomobject]@{ id = '33333333-3333-3333-3333-333333333333'; displayName = 'Ann Admin' })
            Groups           = @([pscustomobject]@{ id = '44444444-4444-4444-4444-444444444444'; displayName = 'Break Glass' })
            RoleDefinitions  = @([pscustomobject]@{ id = '62e90394-69f5-4237-9190-012177145e10'; displayName = 'Global Administrator' })
            ServicePrincipals = @([pscustomobject]@{ appId = '00000002-0000-0ff1-ce00-000000000000'; displayName = 'Office 365 Exchange Online' })
            NamedLocations   = @([pscustomobject]@{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'Head Office' })
        }
    }

    BeforeEach {
        Mock -CommandName New-GraphBulkRequest -MockWith { throw 'live Graph must not be called' }
        Mock -CommandName New-CIPPDbRequest -MockWith { $script:Policy } -ParameterFilter { $Type -eq 'ConditionalAccessPolicies' }
        Mock -CommandName New-CIPPDbRequest -MockWith {
            $Rows = $script:CachedRows[$Type]
            if ($Id) { @($Rows).Where({ $_.id -in $Id }) } else { $Rows }
        } -ParameterFilter { $Type -ne 'ConditionalAccessPolicies' }
        Mock -CommandName Get-CIPPDbItem -MockWith { [pscustomobject]@{ PartitionKey = 'contoso.onmicrosoft.com'; DataCount = 1 } }
    }

    It 'shows a tenant''s cached policies with the cached names, without calling Graph' {
        $Response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ tenantFilter = 'contoso.onmicrosoft.com'; UseReportDB = 'true' }) -TriggerMetadata $null
        $Row = @($Response.Body.Results)[0]

        $Response.StatusCode | Should -Be 200
        $Row.Tenant | Should -Be 'contoso.onmicrosoft.com'
        $Row.includeUsers | Should -Be ('Ann Admin' | Out-String)
        $Row.includeGroups | Should -Be (@('Break Glass', 'No Data') | Out-String)
        $Row.includeRoles | Should -Be ('Global Administrator' | Out-String)
        $Row.includeApplications | Should -Be 'Office 365 Exchange Online,'
        $Row.excludeLocations | Should -Be 'Head Office'
        ($Row.rawjson | ConvertFrom-Json).displayName | Should -Be 'CA300'
        Should -Invoke New-GraphBulkRequest -Times 0
        # Users and groups are point reads, one id each, never the whole type
        Should -Invoke New-CIPPDbRequest -Times 3 -Exactly -ParameterFilter { $Type -in 'Users', 'Groups' -and @($Id).Count -eq 1 }
        Should -Invoke New-CIPPDbRequest -Times 0 -Exactly -ParameterFilter { $Type -in 'Users', 'Groups' -and -not $Id }
    }

    It 'returns 404 for a tenant that has never been cached' {
        Mock -CommandName Get-CIPPDbItem -MockWith { $null }

        $Response = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ tenantFilter = 'contoso.onmicrosoft.com'; UseReportDB = 'true' }) -TriggerMetadata $null

        $Response.StatusCode | Should -Be 404
    }

    It 'pages All Tenants by whole tenants and names each row''s tenant' {
        Mock -CommandName Get-Tenants -MockWith { @([pscustomobject]@{ defaultDomainName = 'a.com' }, [pscustomobject]@{ defaultDomainName = 'b.com' }) }
        Mock -CommandName Get-CIPPDbItem -MockWith { @([pscustomobject]@{ PartitionKey = 'a.com'; DataCount = 300 }, [pscustomobject]@{ PartitionKey = 'b.com'; DataCount = 1 }) }

        $First = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ UseReportDB = 'true'; manualPagination = 'true'; PageSize = '250' }) -TriggerMetadata $null
        $Second = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ UseReportDB = 'true'; manualPagination = 'true'; PageSize = '250'; nextLink = $First.Body.Metadata.nextLink }) -TriggerMetadata $null
        $All = Invoke-ListConditionalAccessPolicies -Request (New-CaRequest -Query @{ UseReportDB = 'true' }) -TriggerMetadata $null

        @($First.Body.Results).Tenant | Should -Be @('a.com')
        $First.Body.Metadata.nextLink | Should -Be 'a.com'
        @($Second.Body.Results).Tenant | Should -Be @('b.com')
        $Second.Body.Metadata.nextLink | Should -BeNullOrEmpty
        @($All.Body.Results).Tenant | Should -Be @('a.com', 'b.com')
        Should -Invoke New-GraphBulkRequest -Times 0
    }
}
