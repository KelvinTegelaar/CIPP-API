# Integrated apps (Microsoft 365 admin center): the request shapes Set-CIPPIntegratedApp sends (captured from the
# admin center and proved live), the deploy/update/reassign decisions in Invoke-CIPPIntegratedAppTemplate, and the
# input guards of the endpoints that take uploads and actions.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Http = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Administration/IntegratedApps'

    class HttpResponseContext {
        [object]$StatusCode
        [object]$Body
    }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function New-GraphPOSTRequest { param($uri, $tenantid, $body, $type, $scope, $AsApp) }
    function New-GraphGetRequest { param($uri, $tenantid, $scope, $AsApp, $NoPagination) }
    function Get-GraphToken { param($tenantid, $scope, $AsApp) @{ Authorization = 'Bearer x' } }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($Context, $Filter, $TableName) }
    function Add-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force, $TableName) }
    function Remove-CIPPAzDataTableEntity { param($Context, $Entity, [switch]$Force, $TableName) }
    function Test-CippTemplateWriteAccess { param($Permission, $PartitionKey, $RowKey) $true }
    function Get-CippException { param($Exception) @{ NormalizedError = $Exception.Exception.Message } }
    function Get-Tenants { param($TenantFilter) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Test-CippAccess { param($Request, [switch]$TenantList) 'AllTenants' }
    function Get-CippBulkStatusCode { param($Total, $Failed) if ($Failed -eq 0) { [HttpStatusCode]::OK } elseif ($Failed -lt $Total) { [HttpStatusCode]::MultiStatus } else { [HttpStatusCode]::InternalServerError } }

    foreach ($File in 'IntegratedApps/ConvertFrom-CIPPIntegratedAppPackage.ps1', 'IntegratedApps/Get-CIPPOutlookAddInUserList.ps1', 'IntegratedApps/Set-CIPPIntegratedApp.ps1', 'IntegratedApps/Invoke-CIPPIntegratedAppTemplate.ps1', 'IntegratedApps/Get-CIPPIntegratedApps.ps1', 'ConvertTo-CIPPODataFilterValue.ps1', 'Get-CippErrorStatusCode.ps1') {
        . (Join-Path $RepoRoot "Modules/CIPPCore/Public/$File")
    }
    . (Join-Path $Http 'Invoke-ExecIntegratedApp.ps1')
    . (Join-Path $Http 'Invoke-AddIntegratedAppTemplate.ps1')
    . (Join-Path $Http 'Invoke-ExecDeployIntegratedAppTemplate.ps1')
    . (Join-Path $Http 'Invoke-ListIntegratedApps.ps1')
    . (Join-Path $Http 'Invoke-ListIntegratedAppSettings.ps1')

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:Store = [PSCustomObject]@{ titleId = 'P_forms'; title = 'Forms'; assetId = 'WA200007012'; activeDirectoryAppId = 'c9a559d2-7aab-4f13-a6ed-e7e9c52aec87'; currentVersion = '1.1.10'; appType = 'FirstParty' }
    $script:Accepted = [PSCustomObject]@{ responseCode = 'OK'; udStatusCode = 'Success'; requestStatus = 'InProgress' }
    function Mock-AddInCaches {
        Mock New-CIPPDbRequest {
            @(
                [PSCustomObject]@{ ExternalDirectoryObjectId = 'u1'; recipientTypeDetails = 'UserMailbox' }
                [PSCustomObject]@{ ExternalDirectoryObjectId = 'u2'; recipientTypeDetails = 'LinkedMailbox' }
                [PSCustomObject]@{ ExternalDirectoryObjectId = 's1'; recipientTypeDetails = 'SharedMailbox' }
            )
        } -ParameterFilter { $Type -eq 'Mailboxes' }
        Mock New-CIPPDbRequest {
            @(
                [PSCustomObject]@{ id = 'g1'; displayName = 'Sales'; members = @(@{ id = 'U2' }, @{ id = 's1' }, @{ id = 'u1' }) }
                [PSCustomObject]@{ id = 'g2'; displayName = 'Shared only'; members = @(@{ id = 's1' }) }
            )
        } -ParameterFilter { $Type -eq 'Groups' }
    }

    function New-AppZip {
        param($Manifest)
        $Stream = [System.IO.MemoryStream]::new()
        $Zip = [System.IO.Compression.ZipArchive]::new($Stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        if ($Manifest) {
            $Writer = [System.IO.StreamWriter]::new($Zip.CreateEntry('manifest.json').Open())
            $Writer.Write(($Manifest | ConvertTo-Json -Depth 5))
            $Writer.Dispose()
        }
        $Zip.Dispose()
        [Convert]::ToBase64String($Stream.ToArray())
    }

    function New-AddInXml {
        param([switch]$Sso)
        $SsoBlock = if ($Sso) { '<WebApplicationInfo><Id>a</Id><Resource>api://x/a</Resource></WebApplicationInfo>' } else { '' }
        $Xml = '<?xml version="1.0" encoding="UTF-8"?><OfficeApp xmlns="http://schemas.microsoft.com/office/appforoffice/1.1" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="MailApp"><Id>a-1</Id><Version>1.6.0</Version><ProviderName>Vendor</ProviderName><DefaultLocale>en-US</DefaultLocale><DisplayName DefaultValue="Vendor Add-in"/>' + $SsoBlock + '</OfficeApp>'
        [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetPreamble() + [System.Text.Encoding]::UTF8.GetBytes($Xml))
    }
}

Describe 'Set-CIPPIntegratedApp' {
    BeforeEach {
        $script:Sent = [System.Collections.Generic.List[object]]::new()
        Mock New-GraphPOSTRequest { $script:Sent.Add(@{ uri = $uri; scope = $scope; body = ($body | ConvertFrom-Json) }); $script:Accepted }
        Mock Write-LogMessage {}
    }

    Context 'request status' {
        BeforeEach {
            Mock Start-Sleep {}
            Mock New-GraphPOSTRequest { [PSCustomObject]@{ responseCode = 'OK'; udStatusCode = 'Success'; requestStatus = 'InProgress'; appManagementRequestID = 'req-1' } }
        }

        It 'waits on the deployment status and reports success without the in-progress note' {
            $script:Polls = 0
            Mock New-GraphGetRequest { $script:Polls++; [PSCustomObject]@{ appsManagementStatus = @([PSCustomObject]@{ status = $(if ($script:Polls -lt 2) { 'InProgress' } else { 'Success' }) }) } }
            Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $script:Store -Everyone | Should -Be 'Deployed Forms to everyone.'
            Should -Invoke New-GraphGetRequest -ParameterFilter { $uri -eq 'https://admin.microsoft.com/fd/addins/api/deploymentRequestStatus/req-1' } -Times 2 -Exactly
        }

        It 'reads availability changes from the availability status route' {
            Mock New-GraphGetRequest { [PSCustomObject]@{ appsManagementStatus = @([PSCustomObject]@{ status = 'Success' }) } }
            $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command BLOCK -App $script:Store
            Should -Invoke New-GraphGetRequest -ParameterFilter { $uri -like '*/appAvailabilityRequestStatus/req-1' } -Times 1 -Exactly
        }

        It 'throws Microsoft''s reason when the request fails' {
            Mock New-GraphGetRequest { [PSCustomObject]@{ appsManagementStatus = @([PSCustomObject]@{ status = 'Failed'; errorReason = 'Error while processing app management request for x with message = Invalid Argument OperationId is null or empty and status code = BadRequest' }) } }
            { Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $script:Store -Everyone } | Should -Throw 'Microsoft could not deploy Forms: Invalid Argument OperationId is null or empty'
        }

        It 'explains an agent permission failure in plain terms' {
            Mock New-GraphGetRequest { [PSCustomObject]@{ appsManagementStatus = @([PSCustomObject]@{ status = 'Failed'; errorReason = 'Mos service: Operation Delete failed with errorCode: Forbidden, errorMessage: {"error":{"message":"Application Administrator is not authorized to deletetitle Agent objects."}}' }) } }
            { Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $script:Store -Everyone } | Should -Throw '*treats Forms as an agent*'
        }

        It 'stops waiting after 15 checks and says the change is still running' {
            Mock New-GraphGetRequest { [PSCustomObject]@{ appsManagementStatus = @([PSCustomObject]@{ status = 'InProgress' }) } }
            Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $script:Store -Everyone | Should -BeLike '*still applying*'
            Should -Invoke New-GraphGetRequest -Times 15 -Exactly
        }
    }

    It 'deploys to everyone on /apps with the admin center scope' {
        $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $script:Store -Everyone
        $script:Sent[0].uri | Should -Be 'https://admin.microsoft.com/fd/addins/api/apps'
        $script:Sent[0].scope | Should -Be 'https://admin.microsoft.com/.default'
        $Item = $script:Sent[0].body.WorkloadManagementList[0]
        $Item.Command | Should -Be 'DEPLOY'
        $Item.ProductID | Should -Be 'P_forms'
        $Item.TitleID | Should -Be 'P_forms'
        $Item.AppsourceAssetID | Should -Be 'WA200007012'
        $Item.Workload | Should -Be 'MetaOS'
        $script:Sent[0].body.UserAssignmentDetails.DeployToEveryone | Should -BeTrue
        $script:Sent[0].body.UserAssignmentDetails.UserAssignmentCategory | Should -Be 'Everyone'
        $script:Sent[0].body.DeploymentRolloutType | Should -Be 'FullRollout'
    }

    It 'deploys to users and groups as members with category None' {
        $Members = @(@{ Id = 'u1'; Type = 'User' }, @{ Id = 'g1'; Type = 'Group' })
        $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $script:Store -Members $Members
        $Assign = $script:Sent[0].body.UserAssignmentDetails
        @($Assign.Members.Type) | Should -Be @('User', 'Group')
        $Assign.DeployToEveryone | Should -BeFalse
        $Assign.UserAssignmentCategory | Should -Be 'None'
    }

    It 'sends availability changes to /availableApps, SpecificUsers for ALLOW' {
        $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command ALLOW -App $script:Store -Members @(@{ Id = 'g1'; Type = 'Group' })
        $script:Sent[0].uri | Should -Be 'https://admin.microsoft.com/fd/addins/api/availableApps'
        $script:Sent[0].body.UserAssignmentDetails.UserAssignmentCategory | Should -Be 'SpecificUsers'
    }

    It 'sends no assignment for <Command>' -TestCases @(@{ Command = 'BLOCK'; Path = 'availableApps' }, @{ Command = 'UNBLOCK'; Path = 'availableApps' }, @{ Command = 'UPDATEAPP'; Path = 'apps' }) {
        $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command $Command -App $script:Store
        $script:Sent[0].uri | Should -Be "https://admin.microsoft.com/fd/addins/api/$Path"
        $script:Sent[0].body.PSObject.Properties['UserAssignmentDetails'] | Should -BeNullOrEmpty
        $script:Sent[0].body.PSObject.Properties['DeploymentRolloutType'] | Should -BeNullOrEmpty
    }

    It 'undeploys with rollout type None' {
        $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command UNDEPLOY -App $script:Store
        $script:Sent[0].body.DeploymentRolloutType | Should -Be 'None'
        $script:Sent[0].body.UserAssignmentDetails.Members.Count | Should -Be 0
    }

    It 'sends a null store id for a custom (LOB) app and keeps its upload operation id' {
        $Lob = [PSCustomObject]@{ titleId = 'T_x'; assetId = ''; currentVersion = '1.0.0'; appType = 'LOB'; mosOperationId = 'op-1' }
        $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $Lob -Everyone
        $Item = $script:Sent[0].body.WorkloadManagementList[0]
        $Item.AppsourceAssetID | Should -BeNullOrEmpty
        $Item.ActiveDirectoryAppId | Should -BeNullOrEmpty
        $Item.MosOperationId | Should -Be 'op-1'
    }

    It 'throws when Microsoft does not accept the change' {
        Mock New-GraphPOSTRequest { [PSCustomObject]@{ udStatusCode = 'Failure'; responseBody = 'nope' } }
        { Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command BLOCK -App $script:Store } | Should -Throw '*did not accept*nope*'
    }

    It 'refuses a deploy with no one to deploy to' {
        { Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command DEPLOY -App $script:Store } | Should -Throw -ExceptionType ([System.ArgumentException])
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }

    Context 'Outlook add-ins uploaded in the admin center (wxpo: titleIds)' {
        BeforeAll { $script:Xml = [PSCustomObject]@{ titleId = 'wxpo:47df7cda-f5ac-48a5-a514-47f90c1a0a1d'; title = 'Recon'; currentVersion = '1.0.0.0'; appType = 'LOB' } }

        It 'removes it by manifest id with a null TitleID, the WXPO workload and the everyone shape' {
            $null = Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command UNDEPLOY -App $script:Xml
            $Item = $script:Sent[0].body.WorkloadManagementList[0]
            $Item.ProductID | Should -Be '47df7cda-f5ac-48a5-a514-47f90c1a0a1d'
            $Item.TitleID | Should -BeNullOrEmpty
            $Item.Workload | Should -Be 'WXPO'
            $Assign = $script:Sent[0].body.UserAssignmentDetails
            $Assign.DeployToEveryone | Should -BeTrue
            $Assign.UserAssignmentCategory | Should -Be 'Everyone'
            @($Assign.Members).Count | Should -Be 0
            $script:Sent[0].body.DeploymentRolloutType | Should -Be 'None'
        }

        It 'refuses <Command>: it can only be removed' -TestCases @(@{ Command = 'DEPLOY' }, @{ Command = 'BLOCK' }, @{ Command = 'UPDATEAPP' }) {
            { Set-CIPPIntegratedApp -TenantFilter $script:Tenant -Command $Command -App $script:Xml -Everyone } | Should -Throw -ExceptionType ([System.ArgumentException])
            Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
        }
    }
}

Describe 'Get-CIPPIntegratedApps' {
    It 'identifies an XML Outlook add-in by its manifest id, which Microsoft lists without a titleId' {
        Mock New-GraphGetRequest { [PSCustomObject]@{ apps = @(
                    [PSCustomObject]@{ titleId = 'P_forms'; title = 'Forms'; workload = 'MetaOS' }
                    [PSCustomObject]@{ titleId = $null; productId = '47df7cda-f5ac-48a5-a514-47f90c1a0a1d'; title = 'Recon'; workload = 'WXPO'; appType = 'LOB' }
                ) } }
        $Apps = (Get-CIPPIntegratedApps -TenantFilter $script:Tenant).Apps
        $Apps.titleId | Should -Be @('P_forms', 'wxpo:47df7cda-f5ac-48a5-a514-47f90c1a0a1d')
        $Apps[1].id | Should -Be 'wxpo:47df7cda-f5ac-48a5-a514-47f90c1a0a1d'
    }
}

Describe 'Invoke-CIPPIntegratedAppTemplate' {
    BeforeAll {
        $script:StoreTemplate = [PSCustomObject]@{ displayName = 'Forms'; appKind = 'Store'; store = [PSCustomObject]@{ titleId = 'P_forms'; title = 'Forms' }; assignment = [PSCustomObject]@{ type = 'Everyone'; groups = @() } }
        $script:CustomTemplate = [PSCustomObject]@{ displayName = 'LOB'; appKind = 'Custom'; custom = [PSCustomObject]@{ manifestId = 'm-1'; version = '1.0.1'; title = 'LOB'; packageId = '11111111-1111-4111-8111-111111111111'; fileName = 'lob.zip' }; assignment = [PSCustomObject]@{ type = 'Groups'; groups = @('Sales') } }
    }
    BeforeEach {
        Mock Set-CIPPIntegratedApp { 'ok' }
        Mock Write-LogMessage {}
        Mock New-GraphGetRequest { @([PSCustomObject]@{ id = 'g-sales'; displayName = 'Sales' }) } -ParameterFilter { $uri -like 'https://graph.microsoft.com/*' }
        Mock New-GraphGetRequest { [PSCustomObject]@{ appDetail = $script:Store } } -ParameterFilter { $uri -like '*/availableApps/*' }
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ RowKey = '11111111-1111-4111-8111-111111111111'; Data = [Convert]::ToBase64String([byte[]](1, 2, 3)) } }
        Mock Invoke-RestMethod { [PSCustomObject]@{ appDetail = [PSCustomObject]@{ titleId = 'T_new'; currentVersion = '1.0.1'; appType = 'LOB'; mosOperationId = 'op-9' } } }
    }

    It 'deploys a store app that is not deployed, to everyone, from its catalog entry' {
        $Result = Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:StoreTemplate -DeployedApps @()
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'DEPLOY' -and $Everyone -and $App.assetId -eq 'WA200007012' } -Times 1 -Exactly
        $Result | Should -BeLike 'Deployed Forms*'
    }

    It 'does nothing when the store app is deployed to everyone' {
        $Deployed = @([PSCustomObject]@{ titleId = 'P_forms'; userAssignmentCategory = 'Everyone' })
        Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:StoreTemplate -DeployedApps $Deployed | Should -BeLike '*already deployed*'
        Should -Invoke Set-CIPPIntegratedApp -Times 0 -Exactly
    }

    It 'deploys again when the assignment differs from the template' {
        $Deployed = @([PSCustomObject]@{ titleId = 'P_forms'; userAssignmentCategory = 'SpecificUsers' })
        $null = Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:StoreTemplate -DeployedApps $Deployed
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'DEPLOY' -and $Everyone } -Times 1 -Exactly
    }

    It 'uploads and deploys a custom app that is not deployed, to the groups found by name' {
        $null = Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:CustomTemplate -DeployedApps @()
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'DEPLOY' -and $App.titleId -eq 'T_new' -and $App.mosOperationId -eq 'op-9' -and $Members[0].Id -eq 'g-sales' -and $Members[0].Type -eq 'Group' } -Times 1 -Exactly
    }

    It 'uploads an update when the deployed custom app is older' {
        $Deployed = @([PSCustomObject]@{ titleId = 'T_old'; manifestId = 'm-1'; currentVersion = '1.0.0'; userAssignmentCategory = 'SpecificUsers' })
        $Result = Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:CustomTemplate -DeployedApps $Deployed
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'UPDATEAPP' } -Times 1 -Exactly
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'DEPLOY' } -Times 0 -Exactly
        $Result | Should -BeLike 'Updated LOB from 1.0.0 to 1.0.1*'
    }

    It 'leaves a custom app alone when the deployed version is <Version> (template 1.0.1)' -TestCases @(@{ Version = '1.0.1' }, @{ Version = '1.2.0' }) {
        $Deployed = @([PSCustomObject]@{ titleId = 'T_old'; manifestId = 'm-1'; currentVersion = $Version; userAssignmentCategory = 'SpecificUsers' })
        $null = Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:CustomTemplate -DeployedApps $Deployed
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
        Should -Invoke Set-CIPPIntegratedApp -Times 0 -Exactly
    }

    It 'fails as not found when a template group does not exist in the tenant' {
        Mock New-GraphGetRequest { @() } -ParameterFilter { $uri -like 'https://graph.microsoft.com/*' }
        { Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:CustomTemplate -DeployedApps @() } | Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException])
        Should -Invoke Set-CIPPIntegratedApp -Times 0 -Exactly
    }
}

Describe 'Invoke-CIPPIntegratedAppTemplate for Outlook add-in manifests' {
    BeforeAll {
        $script:XmlTemplate = [PSCustomObject]@{ displayName = 'Signatures'; appKind = 'Custom'; custom = [PSCustomObject]@{ manifestId = 'a-1'; version = '1.6.1'; title = 'Signatures'; manifestType = 'OfficeXml'; packageId = '11111111-1111-4111-8111-111111111111' }; assignment = [PSCustomObject]@{ type = 'Everyone'; groups = @() } }
    }
    BeforeEach {
        Mock Write-LogMessage {}
        Mock Set-CIPPIntegratedApp { throw 'the admin center path must not be used for add-in manifests' }
        Mock Get-CIPPIntegratedApps { throw 'the admin center path must not be used for add-in manifests' }
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ RowKey = '11111111-1111-4111-8111-111111111111'; Data = [Convert]::ToBase64String([byte[]](60, 79)) } }
    }

    It 'installs a missing add-in for everyone, always on, from the stored manifest' {
        Mock New-ExoRequest { @() } -ParameterFilter { $cmdlet -eq 'Get-App' }
        Mock New-ExoRequest {} -ParameterFilter { $cmdlet -eq 'New-App' }
        Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:XmlTemplate | Should -BeLike 'Installed Signatures 1.6.1*'
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'New-App' -and $cmdParams.OrganizationApp -and $cmdParams.ProvidedTo -eq 'Everyone' -and $cmdParams.DefaultStateForUser -eq 'AlwaysEnabled' -and $cmdParams.FileData.Length -eq 2 } -Times 1 -Exactly
    }

    It 'installs again to update an older add-in' {
        Mock New-ExoRequest { @([PSCustomObject]@{ AppId = 'a-1'; AppVersion = '1.6.0'; ProvidedTo = 'Everyone'; DefaultStateForUser = 'AlwaysEnabled' }) } -ParameterFilter { $cmdlet -eq 'Get-App' }
        Mock New-ExoRequest {} -ParameterFilter { $cmdlet -eq 'New-App' }
        Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:XmlTemplate | Should -Be 'Updated Signatures from 1.6.0 to 1.6.1'
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'New-App' } -Times 1 -Exactly
    }

    It 'only widens an installed add-in that is not on for everyone' {
        Mock New-ExoRequest { @([PSCustomObject]@{ AppId = 'a-1'; AppVersion = '1.6.1'; ProvidedTo = 'SpecificUsers'; DefaultStateForUser = 'Enabled' }) } -ParameterFilter { $cmdlet -eq 'Get-App' }
        Mock New-ExoRequest {} -ParameterFilter { $cmdlet -eq 'Set-App' }
        Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:XmlTemplate | Should -BeLike 'Changed Signatures*everyone'
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'Set-App' -and $cmdParams.Identity -eq 'a-1' -and $cmdParams.ProvidedTo -eq 'Everyone' } -Times 1 -Exactly
    }

    It 'does nothing when the add-in is installed for everyone at the template version or newer' {
        Mock New-ExoRequest { @([PSCustomObject]@{ AppId = 'a-1'; AppVersion = '1.7.0'; ProvidedTo = 'Everyone'; DefaultStateForUser = 'AlwaysEnabled' }) } -ParameterFilter { $cmdlet -eq 'Get-App' }
        Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:XmlTemplate | Should -BeLike '*already installed*'
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'Get-App' } -Times 1 -Exactly
    }

    Context 'for groups' {
        BeforeEach {
            Mock-AddInCaches
            $script:GroupTemplate = [PSCustomObject]@{ displayName = 'Signatures'; appKind = 'Custom'; custom = $script:XmlTemplate.custom; assignment = [PSCustomObject]@{ type = 'Groups'; groups = @('Sales') } }
        }

        It 'installs a missing add-in for the group members who have their own mailbox' {
            Mock New-ExoRequest { @() } -ParameterFilter { $cmdlet -eq 'Get-App' }
            Mock New-ExoRequest {} -ParameterFilter { $cmdlet -eq 'New-App' }
            Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:GroupTemplate | Should -BeLike '*for 2 people'
            Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'New-App' -and $cmdParams.ProvidedTo -eq 'SpecificUsers' -and ($cmdParams.UserList -join ',') -eq 'u1,u2' -and $cmdParams.DefaultStateForUser -eq 'AlwaysEnabled' } -Times 1 -Exactly
        }

        It 'changes the people when the installed list differs' {
            Mock New-ExoRequest { @([PSCustomObject]@{ AppId = 'a-1'; AppVersion = '1.6.1'; ProvidedTo = 'SpecificUsers'; DefaultStateForUser = 'AlwaysEnabled'; UserList = @('u1') }) } -ParameterFilter { $cmdlet -eq 'Get-App' }
            Mock New-ExoRequest {} -ParameterFilter { $cmdlet -eq 'Set-App' }
            Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:GroupTemplate | Should -BeLike 'Changed Signatures*'
            Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'Set-App' -and $cmdParams.Identity -eq 'a-1' -and ($cmdParams.UserList -join ',') -eq 'u1,u2' } -Times 1 -Exactly
        }

        It 'does nothing when the same people have it, in any order or case' {
            Mock New-ExoRequest { @([PSCustomObject]@{ AppId = 'a-1'; AppVersion = '1.6.1'; ProvidedTo = 'SpecificUsers'; DefaultStateForUser = 'AlwaysEnabled'; UserList = @('U2', 'u1') }) } -ParameterFilter { $cmdlet -eq 'Get-App' }
            Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:GroupTemplate | Should -BeLike '*already installed*'
        }

        It 'fails when no member of a group has their own mailbox' {
            $script:GroupTemplate.assignment.groups = @('Shared only')
            { Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $script:GroupTemplate } | Should -Throw '*No member of*'
        }
    }

    It 'makes it available to everyone, off by default, for no one' {
        $None = [PSCustomObject]@{ displayName = 'Signatures'; appKind = 'Custom'; custom = $script:XmlTemplate.custom; assignment = [PSCustomObject]@{ type = 'None'; groups = @() } }
        Mock New-ExoRequest { @() } -ParameterFilter { $cmdlet -eq 'Get-App' }
        Mock New-ExoRequest {} -ParameterFilter { $cmdlet -eq 'New-App' }
        Invoke-CIPPIntegratedAppTemplate -TenantFilter $script:Tenant -Template $None | Out-Null
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'New-App' -and $cmdParams.ProvidedTo -eq 'Everyone' -and $cmdParams.DefaultStateForUser -eq 'Disabled' } -Times 1 -Exactly
    }
}

Describe 'Invoke-ListIntegratedApps' {
    BeforeEach {
        Mock Get-CIPPIntegratedApps { [PSCustomObject]@{ Apps = @([PSCustomObject]@{ titleId = 'P_forms'; title = 'Forms' }); NextLink = 'next' } }
        $Custom = [PSCustomObject]@{ RowKey = '33333333-3333-4333-8333-333333333333'; JSON = (@{ displayName = 'Cloud Radial'; appKind = 'Custom'; custom = @{ manifestId = 'm-1'; version = '2.0.0' } } | ConvertTo-Json -Depth 5) }
        $Store = [PSCustomObject]@{ RowKey = '44444444-4444-4444-8444-444444444444'; JSON = (@{ displayName = 'Forms'; appKind = 'Store'; store = @{ titleId = 'P_forms' } } | ConvertTo-Json -Depth 5) }
        Mock Get-CIPPAzDataTableEntity { @($Custom, $Store) }.GetNewClosure()
        Mock New-ExoRequest { @() }
    }
    BeforeAll {
        function Invoke-List ($Query) { Invoke-ListIntegratedApps -Request ([PSCustomObject]@{ Query = [PSCustomObject]$Query; Params = @{ CIPPEndpoint = 'ListIntegratedApps' } }) }
    }

    It 'needs a single tenant: <Name>' -TestCases @(
        @{ Name = 'none'; Query = @{ type = 'available' } }
        @{ Name = 'AllTenants'; Query = @{ tenantFilter = 'AllTenants'; type = 'available' } }
    ) {
        (Invoke-List $Query).StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        Should -Invoke Get-CIPPIntegratedApps -Times 0 -Exactly
    }

    It 'returns one deployed app as an array' {
        $Response = Invoke-List @{ tenantFilter = 't' }
        , $Response.Body | Should -BeOfType [object[]]
        $Response.Body.Count | Should -Be 1
    }

    It 'lists custom Exchange Outlook add-ins with the deployed apps, leaving out built-in ones' {
        Mock New-ExoRequest { @([PSCustomObject]@{ AppId = 'a-1'; DisplayName = 'Signatures'; AppVersion = '1.6.0'; Type = 'Private'; Enabled = $true; ProvidedTo = 'Everyone' }, [PSCustomObject]@{ AppId = 'b-1'; DisplayName = 'Bing Maps'; Type = 'Default'; Enabled = $true }) }
        $Response = Invoke-List @{ tenantFilter = 't' }
        $Response.Body.titleId | Should -Be @('P_forms', 'exo:a-1')
        $Response.Body[1].appType | Should -Be 'OutlookAddIn'
        $Response.Body[1].userAssignmentCategory | Should -Be 'Everyone'
    }

    It 'still lists deployed apps when Exchange cannot be read' {
        Mock New-ExoRequest { throw 'no Exchange' }
        Mock Write-LogMessage {}
        $Response = Invoke-List @{ tenantFilter = 't' }
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        $Response.Body.titleId | Should -Be @('P_forms')
    }

    It 'lists matching uploaded custom apps before the catalog page with includeCustom' {
        $Response = Invoke-List @{ tenantFilter = 't'; type = 'available'; includeCustom = 'true'; query = 'radial' }
        $Response.Body.Results.titleId | Should -Be @('custom:33333333-3333-4333-8333-333333333333', 'P_forms')
        $Response.Body.Results[0].title | Should -Be 'Cloud Radial (custom app 2.0.0)'
        $Response.Body.Metadata.nextLink | Should -Be 'next'
    }

    It 'leaves custom apps out of <Name>' -TestCases @(
        @{ Name = 'later pages'; Query = @{ tenantFilter = 't'; type = 'available'; includeCustom = 'true'; nextLink = 'p2' } }
        @{ Name = 'a non-matching search'; Query = @{ tenantFilter = 't'; type = 'available'; includeCustom = 'true'; query = 'zzz' } }
        @{ Name = 'requests without includeCustom'; Query = @{ tenantFilter = 't'; type = 'available' } }
    ) {
        (Invoke-List $Query).Body.Results.titleId | Should -Be @('P_forms')
    }
}

Describe 'Invoke-ExecIntegratedApp guards' {
    BeforeEach { Mock Set-CIPPIntegratedApp { 'done' } }

    It 'returns 400 for <Name>' -TestCases @(
        @{ Name = 'no tenant'; Body = @{ titleId = 'P_x'; Action = 'Block' } }
        @{ Name = 'no titleId'; Body = @{ tenantFilter = 't'; Action = 'Block' } }
        @{ Name = 'an unknown action'; Body = @{ tenantFilter = 't'; titleId = 'P_x'; Action = 'Explode' } }
        @{ Name = 'a specific deploy with nobody'; Body = @{ tenantFilter = 't'; titleId = 'P_x'; Action = 'Deploy'; assignTo = 'Specific' } }
        @{ Name = 'deploying an app that comes with the licence'; Body = @{ tenantFilter = 't'; titleId = 'P_x'; Action = 'Deploy'; assignTo = 'Everyone'; preAcquiredByLicense = $true } }
        @{ Name = 'removing an app that comes with the licence'; Body = @{ tenantFilter = 't'; titleId = 'P_x'; Action = 'Undeploy'; preAcquiredByLicense = $true } }
    ) {
        $Response = Invoke-ExecIntegratedApp -Request ([PSCustomObject]@{ Body = [PSCustomObject]$Body; Params = @{ CIPPEndpoint = 'ExecIntegratedApp' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        Should -Invoke Set-CIPPIntegratedApp -Times 0 -Exactly
    }

    It 'removes an Exchange Outlook add-in with Remove-App and refuses other actions on it' {
        Mock New-ExoRequest {}
        Mock Write-LogMessage {}
        $Body = [PSCustomObject]@{ tenantFilter = 't'; titleId = 'exo:a-1'; title = 'Signatures'; Action = 'Undeploy' }
        $Response = Invoke-ExecIntegratedApp -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecIntegratedApp' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'Remove-App' -and $cmdParams.Identity -eq 'a-1' -and $cmdParams.OrganizationApp } -Times 1 -Exactly
        Should -Invoke Set-CIPPIntegratedApp -Times 0 -Exactly

        $Body.Action = 'Block'
        $Response = Invoke-ExecIntegratedApp -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecIntegratedApp' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
    }

    It 'gives an Exchange Outlook add-in to everyone without changing whether it starts on' {
        Mock New-ExoRequest {}
        Mock Write-LogMessage {}
        $Body = [PSCustomObject]@{ tenantFilter = 't'; titleId = 'exo:a-1'; title = 'Signatures'; Action = 'Deploy'; assignTo = 'Everyone' }
        $Response = Invoke-ExecIntegratedApp -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecIntegratedApp' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'Set-App' -and $cmdParams.Identity -eq 'a-1' -and $cmdParams.ProvidedTo -eq 'Everyone' -and -not $cmdParams.ContainsKey('DefaultStateForUser') } -Times 1 -Exactly
        Should -Invoke Set-CIPPIntegratedApp -Times 0 -Exactly
    }

    It 'limits an Exchange Outlook add-in to picked users and picked group members with their own mailbox' {
        Mock New-ExoRequest {}
        Mock Write-LogMessage {}
        Mock-AddInCaches
        $Body = [PSCustomObject]@{ tenantFilter = 't'; titleId = 'exo:a-1'; title = 'Signatures'; Action = 'Deploy'; assignTo = 'Specific'; users = @(@{ value = 'u9'; label = 'X' }); groups = @(@{ value = 'g1'; label = 'Sales' }) }
        $Response = Invoke-ExecIntegratedApp -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecIntegratedApp' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        $Response.Body.Results | Should -Be 'Signatures now goes to 3 people.'
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'Set-App' -and $cmdParams.ProvidedTo -eq 'SpecificUsers' -and ($cmdParams.UserList -join ',') -eq 'u1,u2,u9' } -Times 1 -Exactly
    }

    It 'maps the action case-insensitively and passes the picked members' {
        $Body = [PSCustomObject]@{ tenantFilter = 't'; titleId = 'P_x'; Action = 'allow'; assignTo = 'Specific'; groups = @(@{ value = 'g1'; label = 'G' }) }
        $Response = Invoke-ExecIntegratedApp -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecIntegratedApp' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'ALLOW' -and -not $Everyone -and $Members[0].Id -eq 'g1' -and $Members[0].Type -eq 'Group' } -Times 1 -Exactly
    }
}

Describe 'Invoke-AddIntegratedAppTemplate package checks' {
    BeforeEach {
        $script:Saved = [System.Collections.Generic.List[object]]::new()
        Mock Add-CIPPAzDataTableEntity { $script:Saved.Add($Entity) }
        Mock Get-CIPPAzDataTableEntity {}
        Mock Write-LogMessage {}
    }

    It 'returns 400 for <Name>' -TestCases @(
        @{ Name = 'a file that is not a zip'; Package = [Convert]::ToBase64String([byte[]](1, 2, 3, 4)) }
        @{ Name = 'a zip with no manifest'; Package = 'NOMANIFEST' }
        @{ Name = 'a manifest with no version'; Package = 'NOVERSION' }
    ) {
        $Data = switch ($Package) {
            'NOMANIFEST' { New-AppZip -Manifest $null }
            'NOVERSION' { New-AppZip -Manifest @{ id = 'm-1' } }
            default { $Package }
        }
        $Body = [PSCustomObject]@{ displayName = 'LOB'; appKind = 'Custom'; package = "data:application/x-zip-compressed;base64,$Data" }
        $Response = Invoke-AddIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'AddIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        $script:Saved.Count | Should -Be 0
    }

    It 'saves the package and a template that records the manifest id, version and name' {
        $Data = New-AppZip -Manifest @{ id = 'm-1'; version = '1.0.1'; name = @{ short = 'LOB App' } }
        $Body = [PSCustomObject]@{ displayName = 'LOB'; appKind = 'Custom'; fileName = 'lob.zip'; package = "data:application/x-zip-compressed;base64,$Data"; assignment = [PSCustomObject]@{ type = 'Groups'; groups = @(@{ value = 'Sales'; label = 'Sales' }) } }
        $Response = Invoke-AddIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'AddIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        $Package = $script:Saved | Where-Object { $_.PartitionKey -eq 'Package' }
        $Package.Data | Should -Be $Data
        $Template = ($script:Saved | Where-Object { $_.PartitionKey -eq 'IntegratedAppTemplate' }).JSON | ConvertFrom-Json
        $Template.custom.manifestId | Should -Be 'm-1'
        $Template.custom.version | Should -Be '1.0.1'
        $Template.custom.title | Should -Be 'LOB App'
        $Template.custom.packageId | Should -Be $Package.RowKey
        @($Template.assignment.groups) | Should -Be @('Sales')
    }

    It 'saves an Outlook add-in manifest (.xml) as an Exchange add-in for everyone' {
        $Data = New-AddInXml
        $Body = [PSCustomObject]@{ displayName = 'Signatures'; appKind = 'Custom'; fileName = 'addin.xml'; package = "data:text/xml;base64,$Data"; assignment = [PSCustomObject]@{ type = 'Everyone' } }
        $Response = Invoke-AddIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'AddIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        $Template = ($script:Saved | Where-Object { $_.PartitionKey -eq 'IntegratedAppTemplate' }).JSON | ConvertFrom-Json
        $Template.custom.manifestType | Should -Be 'OfficeXml'
        $Template.custom.manifestId | Should -Be 'a-1'
        $Template.custom.version | Should -Be '1.6.0'
        $Template.custom.title | Should -Be 'Vendor Add-in'
    }

    It 'returns 400 for an add-in manifest <Name>' -TestCases @(
        @{ Name = 'with single sign-on'; Sso = $true; Type = 'Everyone' }
    ) {
        $Data = New-AddInXml -Sso:$Sso
        $Body = [PSCustomObject]@{ displayName = 'Signatures'; appKind = 'Custom'; package = "data:text/xml;base64,$Data"; assignment = [PSCustomObject]@{ type = $Type; groups = @('Sales') } }
        $Response = Invoke-AddIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'AddIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        $script:Saved.Count | Should -Be 0
    }

    It 'returns 400 for a group assignment with no groups' {
        $Body = [PSCustomObject]@{ displayName = 'Forms'; appKind = 'Store'; store = @{ titleId = 'P_forms' }; assignment = [PSCustomObject]@{ type = 'Groups'; groups = @() } }
        $Response = Invoke-AddIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'AddIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
    }
}

Describe 'Invoke-ExecDeployIntegratedAppTemplate with an uploaded package' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock Get-CIPPAzDataTableEntity { throw 'an uploaded package must not read the template or package tables' }
        Mock New-GraphGetRequest { throw 'group ids must not be looked up by name' }
        Mock Get-CIPPIntegratedApps { @{ Apps = @() } }
        Mock Set-CIPPIntegratedApp { 'ok' }
        Mock Invoke-RestMethod { [PSCustomObject]@{ appDetail = [PSCustomObject]@{ titleId = 'T_new'; currentVersion = '1.0.1'; appType = 'LOB' } } }
    }

    It 'uploads a .zip and deploys it to the chosen users and groups by id' {
        $Data = New-AppZip -Manifest @{ id = 'm-1'; version = '1.0.1'; name = @{ short = 'LOB App' } }
        $Body = [PSCustomObject]@{ selectedTenants = @($script:Tenant); fileName = 'lob.zip'; package = "data:application/x-zip-compressed;base64,$Data"; assignTo = 'Specific'; users = @(@{ value = 'u9'; label = 'X' }); groups = @(@{ value = '22222222-2222-4222-8222-222222222222'; label = 'Sales' }) }
        $Response = Invoke-ExecDeployIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecDeployIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        $Response.Body.Results[0].resultText | Should -BeLike '*uploaded and deployed LOB App*'
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        Should -Invoke Set-CIPPIntegratedApp -ParameterFilter { $Command -eq 'DEPLOY' -and -not $Everyone -and ($Members | ForEach-Object { "$($_.Type):$($_.Id)" }) -join ',' -eq 'Group:22222222-2222-4222-8222-222222222222,User:u9' } -Times 1 -Exactly
    }

    It 'installs an .xml add-in for the chosen users and group members with their own mailbox' {
        Mock-AddInCaches
        Mock New-ExoRequest { @() } -ParameterFilter { $cmdlet -eq 'Get-App' }
        Mock New-ExoRequest {} -ParameterFilter { $cmdlet -eq 'New-App' }
        $Body = [PSCustomObject]@{ selectedTenants = @($script:Tenant); fileName = 'addin.xml'; package = "data:text/xml;base64,$(New-AddInXml)"; assignTo = 'Specific'; users = @(@{ value = 'u9' }); groups = @(@{ value = 'g1' }) }
        $Response = Invoke-ExecDeployIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecDeployIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        Should -Invoke New-ExoRequest -ParameterFilter { $cmdlet -eq 'New-App' -and $cmdParams.ProvidedTo -eq 'SpecificUsers' -and ($cmdParams.UserList -join ',') -eq 'u1,u2,u9' } -Times 1 -Exactly
    }

    It 'returns 400 for <Name>' -TestCases @(
        @{ Name = 'a file that is not an app package'; Package = [Convert]::ToBase64String([byte[]](1, 2, 3, 4)); AssignTo = 'Everyone' }
        @{ Name = 'specific people with no one chosen'; Package = 'ZIP'; AssignTo = 'Specific' }
    ) {
        if ($Package -eq 'ZIP') { $Package = New-AppZip -Manifest @{ id = 'm-1'; version = '1.0.1' } }
        $Body = [PSCustomObject]@{ selectedTenants = @($script:Tenant); package = $Package; assignTo = $AssignTo }
        $Response = Invoke-ExecDeployIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecDeployIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::BadRequest)
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It 'deploys only to the tenants a scoped caller may manage' {
        Mock Test-CippAccess { @('aaaaaaaa-0000-0000-0000-000000000000') }
        Mock Get-Tenants {
            [PSCustomObject]@{ customerId = 'aaaaaaaa-0000-0000-0000-000000000000'; defaultDomainName = $script:Tenant }
            [PSCustomObject]@{ customerId = 'bbbbbbbb-0000-0000-0000-000000000000'; defaultDomainName = 'fabrikam.onmicrosoft.com' }
        }
        Mock Invoke-CIPPIntegratedAppTemplate { 'deployed' }
        $Data = New-AppZip -Manifest @{ id = 'm-1'; version = '1.0.1'; name = @{ short = 'LOB App' } }
        $Body = [PSCustomObject]@{ selectedTenants = @(@{ value = $script:Tenant }, @{ value = 'fabrikam.onmicrosoft.com' }); fileName = 'lob.zip'; package = "data:application/x-zip-compressed;base64,$Data"; assignTo = 'Everyone' }
        $Response = Invoke-ExecDeployIntegratedAppTemplate -Request ([PSCustomObject]@{ Body = $Body; Params = @{ CIPPEndpoint = 'ExecDeployIntegratedAppTemplate' } })
        $Response.StatusCode | Should -Be ([HttpStatusCode]::OK)
        Should -Invoke Invoke-CIPPIntegratedAppTemplate -ParameterFilter { $TenantFilter -eq $script:Tenant } -Times 1 -Exactly
        Should -Invoke Invoke-CIPPIntegratedAppTemplate -ParameterFilter { $TenantFilter -eq 'fabrikam.onmicrosoft.com' } -Times 0 -Exactly
    }
}

Describe 'Invoke-ListIntegratedAppSettings' {
    BeforeEach {
        Mock New-GraphGetRequest { [PSCustomObject]@{ settings = [PSCustomObject]@{ areLOBAppsAllowed = $true } } }
        $env:TenantID = 'partner-id'
    }
    AfterAll { Remove-Item env:TenantID -ErrorAction SilentlyContinue }

    It 'flags a partner connection for <Name>' -TestCases @(
        @{ Name = 'a GDAP tenant'; Tenant = [PSCustomObject]@{ customerId = 'c-1'; delegatedPrivilegeStatus = 'granularDelegatedAdminPrivileges' }; Expected = $true }
        @{ Name = 'a direct tenant'; Tenant = [PSCustomObject]@{ customerId = 'c-2'; delegatedPrivilegeStatus = 'directTenant' }; Expected = $false }
        @{ Name = 'the partner tenant'; Tenant = [PSCustomObject]@{ customerId = 'partner-id'; delegatedPrivilegeStatus = 'granularDelegatedAdminPrivileges' }; Expected = $false }
    ) {
        Mock Get-Tenants { $Tenant }.GetNewClosure()
        $Response = Invoke-ListIntegratedAppSettings -Request ([PSCustomObject]@{ Query = [PSCustomObject]@{ tenantFilter = 't' }; Params = @{ CIPPEndpoint = 'ListIntegratedAppSettings' } })
        $Response.Body.partnerConnection | Should -Be $Expected
        $Response.Body.areLOBAppsAllowed | Should -BeTrue
    }
}
