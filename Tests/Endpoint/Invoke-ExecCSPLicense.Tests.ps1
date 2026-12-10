# Pester tests for Invoke-ExecCSPLicense's ScheduleRemoval action.
#
# The scheduled decrease used to run three days BEFORE the renewal date. Microsoft NCE subscriptions
# with a commitment term can only be decreased in the first seven days of a new term, so every such
# task failed with Sherweb's 412 commitment-term-violations error (GitHub issue 1169). The task now runs
# shortly AFTER the renewal date, clamped so it always lands inside that seven-day window.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecCSPLicense.ps1' -File -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $FunctionPath) { throw 'Could not locate Invoke-ExecCSPLicense.ps1 under Modules/' }

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    $TypeAccelerators = [PowerShell].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ([System.Management.Automation.PSTypeName]'HttpStatusCode').Type) {
        $TypeAccelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function Set-SherwebSubscription { param($Headers, $tenantFilter, $SKU, $Add, $Remove, $Quantity) }
    function Remove-SherwebSubscription { param($Headers, $tenantFilter, $SubscriptionIds) }
    function Get-SherwebCurrentSubscription { param($TenantFilter, $CustomerId, $SKU, $ProductName) }
    function Add-CIPPScheduledTask { param($Task, $hidden, $Headers) }
    function Get-CIPPCSPProvider { 'Sherweb' }
    function Set-ExternalCSPSubscription { param($Headers, $TenantFilter, $SKU, $Add, $Remove, $Quantity) }
    function Invoke-ExternalCSPRequest { param($Action, $Headers, $TenantFilter, $Body) }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = $Exception.Exception.Message } }

    . $FunctionPath
    . (Join-Path $RepoRoot 'Modules/CippExtensions/Public/Sherweb/Add-SherwebScheduledLicenseRemoval.ps1')

    function New-ScheduleRequest {
        param([hashtable]$Body = @{})
        $Defaults = @{
            tenantFilter = 'contoso.onmicrosoft.com'
            Action       = 'ScheduleRemoval'
            SKU          = 'SW-P-O365-15-M1M'
            Remove       = 1
        }
        foreach ($Key in $Body.Keys) { $Defaults[$Key] = $Body[$Key] }
        [pscustomobject]@{
            Params  = @{ CIPPEndpoint = 'ExecCSPLicense' }
            Headers = @{ Authorization = 'token' }
            Body    = [pscustomobject]$Defaults
        }
    }

    function New-Subscription {
        param([string]$RenewalDate)
        [pscustomobject]@{
            id             = 'aaaaaaaa-0000-4000-8000-000000000001'
            sku            = 'SW-P-O365-15-M1M'
            productName    = 'Microsoft 365 Business Premium'
            quantity       = 15
            commitmentTerm = [pscustomobject]@{
                type                 = 'Monthly'
                renewalConfiguration = if ($RenewalDate) { [pscustomobject]@{ renewalDate = $RenewalDate } } else { $null }
            }
        }
    }
}

Describe 'Invoke-ExecCSPLicense ScheduleRemoval' {
    BeforeEach {
        $script:Scheduled = $null
        Mock Add-CIPPScheduledTask { $script:Scheduled = $Task }
        $script:RenewalDate = [datetime]::UtcNow.Date.AddDays(30).ToString('yyyy-MM-dd')
        Mock Get-SherwebCurrentSubscription { New-Subscription -RenewalDate $script:RenewalDate }
    }

    It 'schedules the task one day AFTER the renewal date by default' {
        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 200
        $Expected = [datetimeoffset]::new([datetime]::SpecifyKind(([datetime]$script:RenewalDate).AddDays(1), 'Utc')).ToUnixTimeSeconds()
        $script:Scheduled.ScheduledTime | Should -Be $Expected
        $script:Scheduled.Command.value | Should -Be 'Invoke-SherwebScheduledLicenseRemoval'
        $script:Scheduled.Parameters.SKU | Should -Be 'SW-P-O365-15-M1M'
        $script:Scheduled.Parameters.Remove | Should -Be 1
        $Response.Body | Should -BeLike '*1 day(s) after the renewal date*'
    }

    It 'honours a requested number of days after renewal' {
        $null = Invoke-ExecCSPLicense -Request (New-ScheduleRequest -Body @{ DaysAfterRenewal = 3 }) -TriggerMetadata @{}

        $Expected = [datetimeoffset]::new([datetime]::SpecifyKind(([datetime]$script:RenewalDate).AddDays(3), 'Utc')).ToUnixTimeSeconds()
        $script:Scheduled.ScheduledTime | Should -Be $Expected
    }

    It 'never schedules outside the seven-day decrease window' {
        $null = Invoke-ExecCSPLicense -Request (New-ScheduleRequest -Body @{ DaysAfterRenewal = 20 }) -TriggerMetadata @{}

        $Expected = [datetimeoffset]::new([datetime]::SpecifyKind(([datetime]$script:RenewalDate).AddDays(6), 'Utc')).ToUnixTimeSeconds()
        $script:Scheduled.ScheduledTime | Should -Be $Expected
    }

    It 'never schedules before the renewal date, whatever the caller sends' {
        $null = Invoke-ExecCSPLicense -Request (New-ScheduleRequest -Body @{ DaysAfterRenewal = -3 }) -TriggerMetadata @{}

        $RenewalUnix = [datetimeoffset]::new([datetime]::SpecifyKind(([datetime]$script:RenewalDate), 'Utc')).ToUnixTimeSeconds()
        $script:Scheduled.ScheduledTime | Should -BeGreaterThan $RenewalUnix
    }

    It 'refuses when the run date is already in the past' {
        $script:RenewalDate = [datetime]::UtcNow.Date.AddDays(-10).ToString('yyyy-MM-dd')

        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 500
        $Response.Body | Should -BeLike '*already in the past*'
        Should -Invoke Add-CIPPScheduledTask -Times 0
    }

    It 'refuses when the subscription has no renewal date' {
        Mock Get-SherwebCurrentSubscription { New-Subscription -RenewalDate $null }

        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 500
        $Response.Body | Should -BeLike '*does not have a renewal date*'
        Should -Invoke Add-CIPPScheduledTask -Times 0
    }
}

Describe 'Invoke-ExecCSPLicense with External CSP enabled' {
    BeforeEach {
        Mock Get-CIPPCSPProvider { 'ExternalCSP' }
        Mock Set-ExternalCSPSubscription { }
        Mock Invoke-ExternalCSPRequest { }
        Mock Set-SherwebSubscription { }
        Mock Remove-SherwebSubscription { }
        Mock Write-LogMessage { }
    }

    It 'routes a quantity increase to the External CSP setter and never to Sherweb' {
        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest -Body @{ Action = 'Add'; Add = 2 }) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 200
        Should -Invoke Set-ExternalCSPSubscription -Times 1 -Exactly -ParameterFilter { $SKU -eq 'SW-P-O365-15-M1M' -and $Add -eq 2 }
        Should -Invoke Set-SherwebSubscription -Times 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Info' -and $tenant -eq 'contoso.onmicrosoft.com' -and $message -like "*External CSP*Add*" }
    }

    It 'routes a cancel to the vendor cancel call with the subscription ids' {
        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest -Body @{ Action = 'Cancel'; SubscriptionIds = 'sub-1' }) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 200
        Should -Invoke Invoke-ExternalCSPRequest -Times 1 -Exactly -ParameterFilter { $Action -eq 'Cancel' -and $Body.subscriptionIds -contains 'sub-1' }
        Should -Invoke Remove-SherwebSubscription -Times 0
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Info' -and $tenant -eq 'contoso.onmicrosoft.com' -and $message -like "*External CSP*Cancel*" }
    }

    It 'rejects the Sherweb-only scheduled decrease and logs the error' {
        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 500
        $Response.Body | Should -BeLike "*'ScheduleRemoval' action is not supported*"
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Error' -and $tenant -eq 'contoso.onmicrosoft.com' }
    }
}

Describe 'Invoke-ExecCSPLicense Sherweb logbook writes' {
    BeforeEach {
        Mock Get-CIPPCSPProvider { 'Sherweb' }
        Mock Set-SherwebSubscription { }
        Mock Write-LogMessage { }
    }

    It 'logs Info when a live Sherweb license action succeeds' {
        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest -Body @{ Action = 'Add'; Add = 3 }) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 200
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Info' -and $tenant -eq 'contoso.onmicrosoft.com' -and $message -like "*Sherweb*Add*" }
    }

    It 'logs Error when a Sherweb license action throws' {
        Mock Set-SherwebSubscription { throw 'Vendor rejected quantity' }

        $Response = Invoke-ExecCSPLicense -Request (New-ScheduleRequest -Body @{ Action = 'Add'; Add = 3 }) -TriggerMetadata @{}

        $Response.StatusCode | Should -Be 500
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $Sev -eq 'Error' -and $tenant -eq 'contoso.onmicrosoft.com' }
    }
}
