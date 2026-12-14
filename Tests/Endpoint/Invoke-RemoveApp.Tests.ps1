# Pester tests for Invoke-RemoveApp: deletes an Intune mobileApp and, when RemoveRelationships is true,
# clears outgoing links on the app and detaches incoming links from parent apps while preserving unrelated ones.
# The relationship fixtures use the shape Graph returned for a real v4 -> v3 -> v1 supersedence chain: each app lists
# a link with itself as sourceId, and targetType names the other app's role (parent or child).

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    function New-GraphGetRequest { param($uri, $tenantid) }
    function New-GraphPostRequest { param($uri, $type, $Body, $tenant) }
    function Write-LogMessage { param($Headers, $API, $message, $Sev, $tenant, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/Applications/Invoke-RemoveApp.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    $script:ParentId = '7fbeb741-ae74-4068-b54e-54b65a06ff73'
    $script:ChildId = '3f8478f9-9281-4a44-add8-ff637731b87e'
    $script:OtherChildId = 'aaaaaaaa-1111-2222-3333-444444444444'
    $script:BaseUri = 'https://graph.microsoft.com/beta/deviceAppManagement/mobileApps'
}

Describe 'Invoke-RemoveApp' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        Mock New-GraphPostRequest {
            $script:Calls.Add([pscustomobject]@{ Uri = $uri; Type = $type; Body = $Body })
        }
    }

    It 'returns 400 when ID is missing' {
        $Response = Invoke-RemoveApp -Request @{ Query = @{}; Body = @{ tenantFilter = 'contoso.com' }; Headers = @{}; Params = @{ CIPPEndpoint = 'RemoveApp' } }
        $Response.StatusCode | Should -Be 400
    }

    It 'deletes directly without touching relationships when RemoveRelationships is not set' {
        Mock New-GraphGetRequest { throw 'should not query relationships' }

        $Response = Invoke-RemoveApp -Request @{ Query = @{}; Body = @{ tenantFilter = 'contoso.com'; ID = $script:ChildId }; Headers = @{}; Params = @{ CIPPEndpoint = 'RemoveApp' } }

        $Response.StatusCode | Should -Be 200
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].Type | Should -Be 'DELETE'
        $script:Calls[0].Uri | Should -Be "$script:BaseUri/$script:ChildId"
    }

    It 'does not call updateRelationships when the app has no relationships' {
        Mock New-GraphGetRequest { $null }

        $Response = Invoke-RemoveApp -Request @{ Query = @{}; Body = @{ tenantFilter = 'contoso.com'; ID = $script:ChildId; RemoveRelationships = $true }; Headers = @{}; Params = @{ CIPPEndpoint = 'RemoveApp' } }

        $Response.StatusCode | Should -Be 200
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].Type | Should -Be 'DELETE'
        $script:Calls[0].Uri | Should -Be "$script:BaseUri/$script:ChildId"
    }

    It 'clears outgoing relationships on a parent app before deleting it' {
        Mock New-GraphGetRequest {
            @([pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; sourceId = $script:ParentId; targetId = $script:ChildId; targetType = 'child'; supersedenceType = 'update' })
        }

        $Response = Invoke-RemoveApp -Request @{ Query = @{}; Body = @{ tenantFilter = 'contoso.com'; ID = $script:ParentId; RemoveRelationships = $true }; Headers = @{}; Params = @{ CIPPEndpoint = 'RemoveApp' } }

        $Response.StatusCode | Should -Be 200
        $script:Calls.Count | Should -Be 2
        $script:Calls[0].Uri | Should -Be "$script:BaseUri/$script:ParentId/updateRelationships"
        $script:Calls[0].Type | Should -Be 'POST'
        $script:Calls[0].Body | Should -Be '{"relationships":[]}'
        $script:Calls[1].Uri | Should -Be "$script:BaseUri/$script:ParentId"
        $script:Calls[1].Type | Should -Be 'DELETE'
    }

    It 'detaches a child app from its parent, keeping the parent''s other children and its own parent link out of the rewrite' {
        $script:GrandparentId = 'bbbbbbbb-1111-2222-3333-444444444444'
        Mock New-GraphGetRequest {
            if ($uri -eq "$script:BaseUri/$script:ChildId/relationships") {
                return @([pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; sourceId = $script:ChildId; targetId = $script:ParentId; targetType = 'parent'; supersedenceType = 'update' })
            }
            if ($uri -eq "$script:BaseUri/$script:ParentId/relationships") {
                return @(
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; sourceId = $script:ParentId; targetId = $script:ChildId; targetType = 'child'; supersedenceType = 'update' }
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppDependency'; sourceId = $script:ParentId; targetId = $script:OtherChildId; targetType = 'child'; dependencyType = 'detect' }
                    # The parent is itself superseded: this link belongs to the grandparent and must not be posted back as a child
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; sourceId = $script:ParentId; targetId = $script:GrandparentId; targetType = 'parent'; supersedenceType = 'replace' }
                )
            }
        }

        $Response = Invoke-RemoveApp -Request @{ Query = @{}; Body = @{ tenantFilter = 'contoso.com'; ID = $script:ChildId; RemoveRelationships = $true }; Headers = @{}; Params = @{ CIPPEndpoint = 'RemoveApp' } }

        $Response.StatusCode | Should -Be 200
        # The child has no children of its own, so it is not cleared; only the parent is rewritten
        $script:Calls.Count | Should -Be 2
        $script:Calls[0].Uri | Should -Be "$script:BaseUri/$script:ParentId/updateRelationships"
        $Body = $script:Calls[0].Body | ConvertFrom-Json
        @($Body.relationships).targetId | Should -Be @($script:OtherChildId)
        $Body.relationships[0].dependencyType | Should -Be 'detect'
        $script:Calls[1].Type | Should -Be 'DELETE'
    }

    It 'clears its own child links and detaches it from its parent when the app is in the middle of a chain' {
        $script:GrandparentId = 'bbbbbbbb-1111-2222-3333-444444444444'
        Mock New-GraphGetRequest {
            if ($uri -eq "$script:BaseUri/$script:ParentId/relationships") {
                return @(
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; sourceId = $script:ParentId; targetId = $script:ChildId; targetType = 'child'; supersedenceType = 'update' }
                    [pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; sourceId = $script:ParentId; targetId = $script:GrandparentId; targetType = 'parent'; supersedenceType = 'update' }
                )
            }
            if ($uri -eq "$script:BaseUri/$script:GrandparentId/relationships") {
                return @([pscustomobject]@{ '@odata.type' = '#microsoft.graph.mobileAppSupersedence'; sourceId = $script:GrandparentId; targetId = $script:ParentId; targetType = 'child'; supersedenceType = 'update' })
            }
        }

        $Response = Invoke-RemoveApp -Request @{ Query = @{}; Body = @{ tenantFilter = 'contoso.com'; ID = $script:ParentId; RemoveRelationships = $true }; Headers = @{}; Params = @{ CIPPEndpoint = 'RemoveApp' } }

        $Response.StatusCode | Should -Be 200
        $script:Calls.Uri | Should -Be @(
            "$script:BaseUri/$script:ParentId/updateRelationships"
            "$script:BaseUri/$script:GrandparentId/updateRelationships"
            "$script:BaseUri/$script:ParentId"
        )
        $script:Calls[1].Body | Should -Be '{"relationships":[]}'
    }
}
