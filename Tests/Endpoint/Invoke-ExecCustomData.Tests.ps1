# Pester tests for the delete actions of Invoke-ExecCustomData.
#
# A delete acts on the id the request gives, and a schema's row is removed only when Microsoft
# Graph deleted the schema or reports it as not found.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecCustomData.ps1' -File -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $FunctionPath) { throw 'Could not locate Invoke-ExecCustomData.ps1 under Modules/' }

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Get-CippTable { param($TableName) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Remove-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function New-GraphPOSTRequest { param($Type, $Uri, $AsApp, $NoAuthCheck, $tenantid) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Test-CIPPAccess { param($Request, [switch]$TenantList) @('AllTenants') }

    . $FunctionPath
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')

    $script:SavedApplicationId = $env:ApplicationID
    $script:SavedTenantId = $env:TenantID
    $env:ApplicationID = '11111111-1111-1111-1111-111111111111'
    $env:TenantID = '22222222-2222-2222-2222-222222222222'

    function New-DeleteRequest {
        param([string]$Action, [hashtable]$Body)
        return [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ExecCustomData' }
            Headers = @{}
            Query   = @{ Action = $Action }
            Body    = [pscustomobject]$Body
        }
    }

    function New-SchemaRow {
        param([string]$RowKey, [string]$Id)
        return [pscustomobject]@{
            PartitionKey = 'SchemaExtension'
            RowKey       = $RowKey
            JSON         = [string](@{ id = $Id; status = 'InDevelopment' } | ConvertTo-Json -Compress)
        }
    }
}

AfterAll {
    $env:ApplicationID = $script:SavedApplicationId
    $env:TenantID = $script:SavedTenantId
}

Describe 'Invoke-ExecCustomData - DeleteDirectoryExtension' {
    BeforeEach {
        $script:Rows = @([pscustomobject]@{ PartitionKey = 'DirectoryExtension'; RowKey = 'extension_app_costCentre'; JSON = '{}' })
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $script:Rows }
        Mock -CommandName Remove-CIPPAzDataTableEntity -MockWith {}
        Mock -CommandName New-GraphPOSTRequest -MockWith {}
    }

    It 'answers 400 and sends nothing to Graph when id is <Id>' -ForEach @(
        @{ Id = '../../groups/33333333-3333-3333-3333-333333333333' }
        @{ Id = '%2e%2e/%2e%2e/groups/33333333-3333-3333-3333-333333333333' }
        @{ Id = '33333333-3333-3333-3333-333333333333/../../../groups' }
        @{ Id = '' }
    ) {
        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteDirectoryExtension' -Body @{ name = 'extension_app_costCentre'; id = $Id })

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results[0].state | Should -Be 'error'
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'deletes the extension the id names and removes its row when id is <Id>' -ForEach @(
        @{ Id = '33333333-3333-3333-3333-333333333333' }
        @{ Id = '{33333333-3333-3333-3333-333333333333}' }
    ) {
        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteDirectoryExtension' -Body @{ name = 'extension_app_costCentre'; id = $Id })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.state | Should -Be 'success'
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $Type -eq 'DELETE' -and
            $tenantid -eq '22222222-2222-2222-2222-222222222222' -and
            $Uri -eq "https://graph.microsoft.com/beta/applications(appId='11111111-1111-1111-1111-111111111111')/extensionProperties/33333333-3333-3333-3333-333333333333"
        }
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -eq 'extension_app_costCentre' }
    }
}

Describe 'Invoke-ExecCustomData - DeleteSchema' {
    BeforeEach {
        $script:Rows = @(
            New-SchemaRow -RowKey 'staff' -Id 'extabcd1234_staff'
            New-SchemaRow -RowKey 'staffing' -Id 'extabcd1234_staffing'
        )
        Mock -CommandName Get-CIPPAzDataTableEntity -MockWith { $script:Rows }
        Mock -CommandName Remove-CIPPAzDataTableEntity -MockWith {}
        Mock -CommandName New-GraphPOSTRequest -MockWith {}
    }

    It 'answers 400, sends nothing to Graph and keeps the rows when id is <Id>' -ForEach @(
        @{ Id = '../groups/33333333-3333-3333-3333-333333333333?staff' }
        @{ Id = 'extabcd1234_staff/../../groups' }
    ) {
        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = $Id })

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results[0].state | Should -Be 'error'
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'answers 400 and sends nothing to Graph when the id ends with a line break' {
        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = "extabcd1234_staffing`n" })

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results[0].state | Should -Be 'error'
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'deletes only the schema whose stored id equals the request id' {
        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = 'extabcd1234_staffing' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.state | Should -Be 'success'
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $Type -eq 'DELETE' -and $Uri -eq 'https://graph.microsoft.com/v1.0/schemaExtensions/extabcd1234_staffing'
        }
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter {
            @($Entity).Count -eq 1 -and $Entity.RowKey -eq 'staffing'
        }
    }

    It 'answers 404 for an id no row stores, even when a row key is part of it' {
        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = 'extabcd1234_staffroom' })

        $Response.StatusCode | Should -Be 404
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'answers 404 and keeps the row when the id differs from the stored id only in letter case' {
        $script:Rows = @(New-SchemaRow -RowKey 'Staff' -Id 'extabcd1234_Staff')
        Mock -CommandName New-GraphPOSTRequest -MockWith {
            $GraphException = [System.Exception]::new("Resource 'extabcd1234_staff' does not exist or one of its queried reference-property objects are not present.")
            $GraphException.Data['RawErrorBody'] = '{"error":{"code":"Request_ResourceNotFound","message":"Resource ''extabcd1234_staff'' does not exist or one of its queried reference-property objects are not present."}}'
            throw $GraphException
        }

        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = 'extabcd1234_staff' })

        $Response.StatusCode | Should -Be 404
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'answers 500 with the Graph error and keeps the row when Graph does not delete the schema' {
        Mock -CommandName New-GraphPOSTRequest -MockWith {
            $GraphException = [System.Exception]::new('Insufficient privileges to complete the operation.')
            $GraphException.Data['RawErrorBody'] = '{"error":{"code":"Authorization_RequestDenied","message":"Insufficient privileges to complete the operation."}}'
            throw $GraphException
        }

        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = 'extabcd1234_staffing' })

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results[0].state | Should -Be 'error'
        $Response.Body.Results[0].resultText | Should -BeLike '*Insufficient privileges*'
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'answers 500 and keeps the row when the Graph error is not a not-found error code (<Name>)' -ForEach @(
        @{ Name = 'another code'; Message = 'The resource does not exist or access is denied'; RawErrorBody = '{"error":{"code":"Authorization_RequestDenied","message":"The resource does not exist or access is denied"}}' }
        @{ Name = 'no error body'; Message = "Resource 'extabcd1234_staffing' does not exist or one of its queried reference-property objects are not present."; RawErrorBody = $null }
        @{ Name = 'a body that is not JSON'; Message = 'Resource does not exist'; RawErrorBody = '<html>ResourceNotFound: the resource does not exist</html>' }
    ) {
        Mock -CommandName New-GraphPOSTRequest -MockWith {
            $GraphException = [System.Exception]::new($Message)
            if ($RawErrorBody) { $GraphException.Data['RawErrorBody'] = $RawErrorBody }
            throw $GraphException
        }

        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = 'extabcd1234_staffing' })

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results[0].state | Should -Be 'error'
        $Response.Body.Results[0].resultText | Should -BeLike "*$Message*"
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'removes the row when Graph reports the schema as not found (<Code>)' -ForEach @(
        @{ Code = 'Request_ResourceNotFound' }
        @{ Code = 'ResourceNotFound' }
    ) {
        Mock -CommandName New-GraphPOSTRequest -MockWith {
            $GraphException = [System.Exception]::new('The schema could not be found.')
            $GraphException.Data['RawErrorBody'] = '{"error":{"code":"' + $Code + '","message":"The schema could not be found."}}'
            throw $GraphException
        }

        $Response = Invoke-ExecCustomData -Request (New-DeleteRequest -Action 'DeleteSchema' -Body @{ id = 'extabcd1234_staffing' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.state | Should -Be 'success'
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Entity.RowKey -eq 'staffing' }
    }
}
