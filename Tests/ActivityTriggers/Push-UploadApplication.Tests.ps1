# Pester tests for the app body a queued Chocolatey or MSP app reaches the Graph write helper with, run through the real
# Get-CIPPTextReplacement so a variable's value reaches the command lines exactly as in production.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:PreviousRootPath = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot
    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    $script:Tenants = @(
        [pscustomobject]@{ customerId = 'cust-north'; defaultDomainName = 'north.example'; displayName = 'North %site%' }
        [pscustomobject]@{ customerId = 'cust-obrien'; defaultDomainName = 'obrien.example'; displayName = 'Dental' }
    )
    $script:VariableRows = @(
        [pscustomobject]@{ PartitionKey = 'AllTenants'; RowKey = 'region'; Value = "g'h" }
        [pscustomobject]@{ PartitionKey = 'cust-north'; RowKey = 'site'; Value = 'north' }
        [pscustomobject]@{ PartitionKey = 'cust-obrien'; RowKey = 'site'; Value = "O'Brien" }
    )

    function Get-Tenants {
        param($TenantFilter, [switch]$IncludeErrors)
        if ($TenantFilter) { $script:Tenants.Where({ $TenantFilter -in $_.customerId, $_.defaultDomainName }) } else { $script:Tenants }
    }
    function Get-CIPPTenantGroupVariables { param($CustomerId) @{} }
    function Get-CIPPTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity {
        param($TableName, $Filter)
        if ($TableName -eq 'apps') { return $script:QueueRow }
        $script:VariableRows.Where({ $Filter -match "PartitionKey eq '$($_.PartitionKey)'" })
    }
    function Add-CIPPAzDataTableEntity {
        param($TableName, $Entity, [switch]$Force)
        if ($TableName -eq 'apps') { $script:QueueRow = [pscustomobject]$Entity }
    }
    function Remove-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Resolve-CippBulkSelectedTenant { param($Request, $SelectedTenants) $SelectedTenants }
    function New-GraphGetRequest { param($uri, $tenantid) }
    function New-GraphPostRequest {
        param($Uri, $tenantid, $Body, $Type)
        $script:Created[$tenantid] = @{ Body = $Body; Sent = Get-CIPPTextReplacement -TenantFilter $tenantid -Text $Body -EscapeForJson }
        [pscustomobject]@{ id = 'app-0001' }
    }
    function Add-CIPPWin32LobAppContent { param($AppId, $FilePath, $FileName, $UnencryptedSize, $EncryptionInfo, $TenantFilter, $APIName, $Headers) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) }

    foreach ($Helper in 'ConvertTo-CIPPScriptBlockValue.ps1', 'ConvertTo-CIPPSafePwshArg.ps1', 'Merge-CIPPListVariableValue.ps1', 'Get-CIPPTextReplacement.ps1', 'Add-CIPPPackagedApplication.ps1', 'Get-CIPPMSPAppInstallCommand.ps1', 'New-CIPPIntuneAppDeployment.ps1', 'Invoke-AddChocoApp.ps1', 'Invoke-AddMSPApp.ps1', 'Push-UploadApplication.ps1') {
        . (Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter $Helper -File | Select-Object -First 1 -ExpandProperty FullName)
    }

    function Get-UploadedApp {
        param($Body, $SelectedTenants, $Endpoint = 'AddChocoApp')
        $script:QueueRow = $null
        $script:Created = @{}
        $script:CIPPVariableMemo = $null
        $Body | Add-Member -NotePropertyName selectedTenants -NotePropertyValue $SelectedTenants
        $null = & "Invoke-$Endpoint" -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = $Endpoint }; Headers = @{}; Body = $Body })
        $script:CIPPVariableMemo = $null
        Push-UploadApplication -Item @{ Name = $script:QueueRow.RowKey }
        $script:Created
    }
}

AfterAll {
    $env:CIPPRootPath = $script:PreviousRootPath
}

Describe 'Push-UploadApplication Chocolatey command lines' {
    BeforeDiscovery {
        $Selections = @(
            @{ Name = 'one tenant at a time'; Selected = @([pscustomobject]@{ defaultDomainName = 'obrien.example' }) }
            @{ Name = 'All Tenants'; Selected = @([pscustomobject]@{ defaultDomainName = 'AllTenants' }) }
        )
    }

    It 'sends each value as one quoted argument for <Name>' -ForEach $Selections {
        $Created = Get-UploadedApp -SelectedTenants $Selected -Body ([pscustomobject]@{
                PackageName     = 'git'
                ApplicationName = 'Git'
                description     = 'Git for %tenantname%'
                CustomRepo      = '\\repo.example\%site%\'
                customArguments = '--params "%site%" Zoë 100% %region% %tenantname%'
            })

        $Sent = $Created['obrien.example'].Sent | ConvertFrom-Json
        $Sent.installCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomRepo '\\repo.example\O''Brien\' -CustomArguments '--params `"O''Brien`" Zoë 100% g''h Dental'"
        $Sent.uninstallCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Uninstall.ps1 -Packagename 'git'"
        $Sent.description | Should -BeExactly 'Git for Dental'
        $Sent.PSObject.Properties.Name | Should -Not -Contain 'cmdLine'
        ($Created['obrien.example'].Body -split "`n").Where({ $_ -match '^\s*"(un)?installCommandLine"' }) | Should -Not -Match '%'
    }

    It 'builds an All Tenants deployment for each tenant and leaves a token inside a tenant name as written' {
        $Created = Get-UploadedApp -SelectedTenants @([pscustomobject]@{ defaultDomainName = 'AllTenants' }) -Body ([pscustomobject]@{
                PackageName     = 'git'
                ApplicationName = 'Git'
                customArguments = '--params %site% %tenantname%'
            })

        ($Created['north.example'].Sent | ConvertFrom-Json).installCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomArguments '--params north North %site%'"
        ($Created['obrien.example'].Sent | ConvertFrom-Json).installCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\Install.ps1 -InstallChoco -Packagename 'git' -CustomArguments '--params O''Brien Dental'"
    }

    It 'builds the same body when the stored All Tenants deployment is uploaded again' {
        $First = Get-UploadedApp -SelectedTenants @([pscustomobject]@{ defaultDomainName = 'AllTenants' }) -Body ([pscustomobject]@{
                PackageName     = 'git'
                ApplicationName = 'Git'
                customArguments = '--params %site%'
            })
        $script:Created = @{}
        Push-UploadApplication -Item @{ Name = $script:QueueRow.RowKey }

        $script:QueueRow.status | Should -BeExactly 'Deployed'
        $script:Created['obrien.example'].Body | Should -BeExactly $First['obrien.example'].Body
    }
}

Describe 'Push-UploadApplication MSP app command lines' {
    BeforeDiscovery {
        $Selections = @(
            @{ Name = 'one tenant at a time'; Key = 'cust-obrien'; Selected = @([pscustomobject]@{ customerId = 'cust-obrien'; defaultDomainName = 'obrien.example' }) }
            @{ Name = 'All Tenants'; Key = 'AllTenants'; Selected = @([pscustomobject]@{ customerId = 'AllTenants'; defaultDomainName = 'AllTenants' }) }
        )
    }

    It 'sends each value as one quoted argument for <Name>' -ForEach $Selections {
        $Created = Get-UploadedApp -Endpoint 'AddMSPApp' -SelectedTenants $Selected -Body ([pscustomobject]@{
                DisplayName = 'Automate'
                RMMName     = [pscustomobject]@{ value = 'automate' }
                params      = [pscustomobject]@{
                    Server         = 'https://%site%.example'
                    InstallerToken = [pscustomobject]@{ $Key = 'tok "100%" Zoë %region% %tenantname%' }
                    LocationID     = [pscustomobject]@{ $Key = '12' }
                }
            })

        $Sent = $Created['obrien.example'].Sent | ConvertFrom-Json
        $Sent.installCommandLine | Should -BeExactly "c:\windows\sysnative\windowspowershell\v1.0\powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Server 'https://O''Brien.example' -InstallerToken 'tok `"100%`" Zoë g''h Dental' -LocationID '12'"
        $Sent.uninstallCommandLine | Should -BeExactly "c:\windows\sysnative\windowspowershell\v1.0\powershell.exe -ExecutionPolicy Bypass .\uninstall.ps1 -Server 'https://O''Brien.example'"
        [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Sent.detectionRules[0].scriptContent)) | Should -Match ([regex]::Escape("`$ServerAddress = 'https://O''Brien.example'"))
        $Sent.PSObject.Properties.Name | Should -Not -Contain 'params'
        ($Created['obrien.example'].Body -split "`n").Where({ $_ -match '^\s*"(un)?installCommandLine"' }) | Should -Not -Match '%'
    }

    It 'builds an All Tenants deployment for each tenant and leaves a token inside a tenant name as written' {
        $Created = Get-UploadedApp -Endpoint 'AddMSPApp' -SelectedTenants @([pscustomobject]@{ customerId = 'AllTenants'; defaultDomainName = 'AllTenants' }) -Body ([pscustomobject]@{
                DisplayName = 'Ninja'
                RMMName     = [pscustomobject]@{ value = 'ninja' }
                params      = [pscustomobject]@{ NinjaToken = [pscustomobject]@{ AllTenants = 'tok-%site% %tenantname%' } }
            })

        ($Created['north.example'].Sent | ConvertFrom-Json).installCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Token 'tok-north North %site%'"
        ($Created['obrien.example'].Sent | ConvertFrom-Json).installCommandLine | Should -BeExactly "powershell.exe -ExecutionPolicy Bypass .\install.ps1 -Token 'tok-O''Brien Dental'"
    }

    It 'builds the same body when the stored All Tenants deployment is uploaded again' {
        $First = Get-UploadedApp -Endpoint 'AddMSPApp' -SelectedTenants @([pscustomobject]@{ customerId = 'AllTenants'; defaultDomainName = 'AllTenants' }) -Body ([pscustomobject]@{
                DisplayName = 'Ninja'
                RMMName     = [pscustomobject]@{ value = 'ninja' }
                params      = [pscustomobject]@{ NinjaToken = [pscustomobject]@{ AllTenants = 'tok-%site%' } }
            })
        $script:Created = @{}
        Push-UploadApplication -Item @{ Name = $script:QueueRow.RowKey }

        $script:QueueRow.status | Should -BeExactly 'Deployed'
        $script:Created['obrien.example'].Body | Should -BeExactly $First['obrien.example'].Body
    }
}
