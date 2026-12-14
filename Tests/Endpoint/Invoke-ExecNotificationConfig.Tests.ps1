BeforeAll {
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $accelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }
    function Get-CIPPTable { @{} }
    function Get-CIPPAzDataTableEntity { [pscustomobject]@{ webhook = 'https://hooks.contoso.com/cipp'; webhookAuthType = 'Bearer'; webhookAuthToken = 'SentToKeyVault' } }
    function Add-CIPPAzDataTableEntity { param($Entity) $script:Saved = $Entity }
    function Assert-CIPPWebhookDestination { }
    function Remove-ExtensionAPIKey { param($Extension) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev) }
    function Test-CIPPAccess { param($Request, [switch]$TenantList) 'AllTenants' }
    . "$PSScriptRoot/../../Modules/CIPPCore/Public/Set-CIPPNotificationConfig.ps1"
    . "$PSScriptRoot/../../Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ExecNotificationConfig.ps1"
}

Describe 'Invoke-ExecNotificationConfig' {
    It 'answers <Status> when the page saves a new webhook address with <Name>' -ForEach @(
        @{ Name = 'the stored token left as loaded'; Type = 'Bearer'; Status = 400; Results = 'Failed to set configuration: The webhook address changed, so the stored bearer token is not reused*' }
        @{ Name = 'authentication set to None'; Type = 'None'; Status = 200; Results = 'Successfully set the configuration*' }
    ) {
        $script:Saved = $null
        $Body = [pscustomobject]@{ webhook = 'https://hooks2.contoso.com/cipp'; webhookAuthType = [pscustomobject]@{ label = $Type; value = $Type }; webhookAuthToken = 'SentToKeyVault' }

        $Response = Invoke-ExecNotificationConfig -Request @{ Params = @{ CIPPEndpoint = 'ExecNotificationConfig' }; Headers = @{}; Body = $Body }

        $Response.StatusCode | Should -Be $Status
        $Response.Body.Results | Should -BeLike $Results
        [bool]$script:Saved | Should -Be ($Status -eq 200)
    }
}
