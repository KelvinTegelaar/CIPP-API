# Pester tests for Invoke-ExecDownloadAppPackage: one decrypted copy per package, reused while a link to it
# stays valid for at least an hour, prepared again once it is older, failed or abandoned.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    function Get-CIPPAppPackageStorage { param($PackageId) [pscustomobject]@{ ConnectionString = 'DefaultEndpointsProtocol=https;AccountName=testacct;AccountKey=AAAA;EndpointSuffix=core.windows.net'; Custom = $false } }
    function Get-CIPPTable { param($TableName) @{ Table = $TableName } }
    function Get-CIPPAzDataTableEntity { param($Table, $Filter) }
    function Add-CippQueueMessage { param($Cmdlet, $Parameters) $true }
    function New-CIPPAzStorageRequest { param($Service, $ConnectionString, $Resource, $Method, $QueryParams, $Headers, $ContentType, $Body) }
    function New-CIPPAzServiceSAS { param($AccountName, $AccountKey, $Service, $SignedResource, $ResourcePath, $Permissions, $ExpiryTime, $ContentDisposition, $ConnectionString) }
    function Write-LogMessage { param($headers, $API, $message, $Sev) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CippErrorStatusCode.ps1')
    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/Applications/Invoke-ExecDownloadAppPackage.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))
    $script:PackageId = '6f1c2a3b-1111-2222-3333-444455556666'

    function New-Request { param([switch]$Status) @{ Body = @{ packageId = $script:PackageId; status = [bool]$Status }; Headers = @{}; Params = @{ CIPPEndpoint = 'ExecDownloadAppPackage' } } }
    # The copy's status.json as the storage mock returns it; $null means no copy yet
    function Set-CopyStatus { param($Status) $script:StatusBytes = if ($Status) { [Text.Encoding]::UTF8.GetBytes(($Status | ConvertTo-Json -Compress)) } }
    function Ready { param([TimeSpan]$Age) @{ state = 'ready'; fileName = 'Setup.zip'; blobPath = "app-packages/downloads/$($script:PackageId)/Setup.zip"; size = 123; preparedAt = [DateTime]::UtcNow.Subtract($Age).ToString('o') } }
}

Describe 'Invoke-ExecDownloadAppPackage' {
    BeforeEach {
        $script:Writes = [System.Collections.Generic.List[object]]::new()
        Set-CopyStatus $null
        Mock New-CIPPAzStorageRequest {
            if ($Method -in 'PUT', 'DELETE') { $script:Writes.Add(@{ Method = $Method; Resource = $Resource; Body = $Body }); return }
            if ($script:StatusBytes) { [pscustomobject]@{ Bytes = $script:StatusBytes } }
        }
        Mock Get-CIPPAzDataTableEntity { @([pscustomobject]@{ JSON = "{`"config`":`"{\`"packageId\`":\`"$($script:PackageId)\`"}`"}" }) }
        Mock Add-CippQueueMessage { $true }
        Mock New-CIPPAzServiceSAS { [pscustomobject]@{ ResourceUri = 'https://testacct.blob.core.windows.net/app-packages/downloads/x/Setup.zip'; Token = '?sp=r&sig=abc' } }
    }

    It 'rejects a non-GUID packageId with 400' {
        $Response = Invoke-ExecDownloadAppPackage -Request @{ Body = @{ packageId = 'not-a-guid' }; Headers = @{}; Params = @{} }
        $Response.StatusCode | Should -Be 400
    }

    It 'returns 404 when no template references the package' {
        Mock Get-CIPPAzDataTableEntity { @([pscustomobject]@{ JSON = '{"Apps":[]}' }) }

        (Invoke-ExecDownloadAppPackage -Request (New-Request)).StatusCode | Should -Be 404
        Should -Invoke Add-CippQueueMessage -Times 0
    }

    It 'prepares a copy when there is none, marking it as preparing first' {
        $Response = Invoke-ExecDownloadAppPackage -Request (New-Request)

        $Response.StatusCode | Should -Be 202
        $Response.Body.Results.preparing | Should -BeTrue
        Should -Invoke Add-CippQueueMessage -Times 1 -Exactly -ParameterFilter { $Cmdlet -eq 'Export-CIPPAppPackageInstaller' -and $Parameters.PackageId -eq $script:PackageId }
        $script:Writes[0].Resource | Should -Be "app-packages/downloads/$($script:PackageId)/status.json"
        ($script:Writes[0].Body | ConvertFrom-Json).state | Should -Be 'preparing'
    }

    It 'reuses a copy with at least an hour left, linking until the copy expires' {
        Set-CopyStatus (Ready ([TimeSpan]::FromHours(2)))

        $Response = Invoke-ExecDownloadAppPackage -Request (New-Request)

        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.url | Should -Be 'https://testacct.blob.core.windows.net/app-packages/downloads/x/Setup.zip?sp=r&sig=abc'
        Should -Invoke Add-CippQueueMessage -Times 0
        $script:Writes.Count | Should -Be 0
        $Expected = [DateTime]::UtcNow.AddHours(2)
        Should -Invoke New-CIPPAzServiceSAS -Times 1 -Exactly -ParameterFilter { $Permissions -eq 'r' -and [Math]::Abs(($ExpiryTime - $Expected).TotalMinutes) -lt 1 }
    }

    It 'prepares the copy again when less than an hour is left, or when it failed' -ForEach @(
        @{ Case = 'nearly expired'; Status = { Ready ([TimeSpan]::FromMinutes(200)) } }
        @{ Case = 'failed'; Status = { @{ state = 'failed'; error = 'boom' } } }
        @{ Case = 'abandoned preparation'; Status = { @{ state = 'preparing'; startedAt = [DateTime]::UtcNow.AddMinutes(-90).ToString('o') } } }
    ) {
        Set-CopyStatus (& $Status)

        (Invoke-ExecDownloadAppPackage -Request (New-Request)).StatusCode | Should -Be 202
        Should -Invoke Add-CippQueueMessage -Times 1 -Exactly
    }

    It 'waits for a preparation that is still running instead of starting another' {
        Set-CopyStatus @{ state = 'preparing'; startedAt = [DateTime]::UtcNow.AddMinutes(-5).ToString('o') }

        (Invoke-ExecDownloadAppPackage -Request (New-Request)).StatusCode | Should -Be 202
        Should -Invoke Add-CippQueueMessage -Times 0
        $script:Writes.Count | Should -Be 0
    }

    It 'removes the preparing marker and fails when the job cannot be queued' {
        Mock Add-CippQueueMessage { $false }

        (Invoke-ExecDownloadAppPackage -Request (New-Request)).StatusCode | Should -Be 500
        $script:Writes[-1].Method | Should -Be 'DELETE'
    }

    It 'polls: preparing until ready, the link when ready, 500 when it failed' {
        Set-CopyStatus @{ state = 'preparing'; startedAt = [DateTime]::UtcNow.ToString('o') }
        $Poll = Invoke-ExecDownloadAppPackage -Request (New-Request -Status)
        $Poll.StatusCode | Should -Be 200
        $Poll.Body.Results.preparing | Should -BeTrue

        Set-CopyStatus (Ready ([TimeSpan]::FromSeconds(5)))
        (Invoke-ExecDownloadAppPackage -Request (New-Request -Status)).Body.Results.fileName | Should -Be 'Setup.zip'

        Set-CopyStatus @{ state = 'failed'; error = 'Decryption failed' }
        $Failed = Invoke-ExecDownloadAppPackage -Request (New-Request -Status)
        $Failed.StatusCode | Should -Be 500
        $Failed.Body.Results | Should -Be 'Decryption failed'

        Should -Invoke Add-CippQueueMessage -Times 0
        Should -Invoke Get-CIPPAzDataTableEntity -Times 0
    }
}
