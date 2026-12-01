# Lists what DNSHealth can detect, custom providers included; the tenant group rule picker also asks for Unknown.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    $DnsHealth = Get-ChildItem (Join-Path $RepoRoot 'Modules/DNSHealth') -Directory | Sort-Object Name -Descending | Select-Object -First 1
    Import-Module (Join-Path $DnsHealth.FullName 'DNSHealth.psd1') -Force
    function Register-CIPPMailProviders { param([switch]$Force) $script:Registered = $Force.IsPresent }
    function Get-CIPPTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter, $Property) $script:ProviderRows }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ListMailProviders.ps1')
}

AfterAll { Remove-Module DNSHealth -ErrorAction SilentlyContinue }

Describe 'Invoke-ListMailProviders' {
    BeforeEach {
        $script:Registered = $false
        $script:ProviderRows = @()
    }

    It 'lists every DNSHealth provider as an array, without Unknown by default' {
        $Response = Invoke-ListMailProviders -Request ([pscustomobject]@{ Query = @{}; Headers = @{} })
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $Names = @($Response.Body.Name)
        $Names | Should -Contain 'Microsoft 365'
        $Names | Should -Contain 'Barracuda Email Gateway Defense'
        $Names | Should -Not -Contain 'Unknown'
        $Names.Count | Should -Be @(Get-MailProvider).Count
    }

    It 'adds Unknown when includeUnknown is set' {
        $Names = @((Invoke-ListMailProviders -Request ([pscustomobject]@{ Query = @{ includeUnknown = 'true' }; Headers = @{} })).Body.Name)
        $Names | Should -Contain 'Unknown'
        $Names.Count | Should -Be (@(Get-MailProvider).Count + 1)
    }

    It 'includes custom providers registered in the session' {
        Add-MailProvider -Name 'Test Custom Filter' -MxMatch 'mx\.testfilter\.example' | Out-Null
        try {
            $Row = @((Invoke-ListMailProviders -Request ([pscustomobject]@{ Query = @{}; Headers = @{} })).Body).Where({ $_.Name -eq 'Test Custom Filter' })
            $Row.Count | Should -Be 1
            $Row[0].Source | Should -Be 'Custom'
        } finally {
            Remove-MailProvider -Name 'Test Custom Filter' -Force
        }
    }

    It 'reloads stored custom providers first, skipping the per-worker memo' {
        Invoke-ListMailProviders -Request ([pscustomobject]@{ Query = @{}; Headers = @{} }) | Out-Null
        $script:Registered | Should -BeTrue
    }

    It 'returns the matching patterns, comments and RowKey, and flags a custom override of a built-in' {
        $script:ProviderRows = @([pscustomobject]@{ PartitionKey = 'MailProviders'; RowKey = 'row-1'; Name = 'Microsoft 365' })
        Add-MailProvider -Name 'Microsoft 365' -MxMatch 'mx\.custom-m365\.example' -SpfInclude 'spf.custom.example' -Selectors 'a', 'b' -DkimComment 'https://docs.example' | Out-Null
        try {
            $Body = @((Invoke-ListMailProviders -Request ([pscustomobject]@{ Query = @{}; Headers = @{} })).Body)
            $Row = $Body.Where({ $_.Name -eq 'Microsoft 365' })
            $Row.Count | Should -Be 1
            $Row[0].Source | Should -Be 'Custom'
            $Row[0].RowKey | Should -Be 'row-1'
            $Row[0].OverridesBuiltIn | Should -BeTrue
            $Row[0].MxMatch | Should -Be 'mx\.custom-m365\.example'
            $Row[0].Selectors | Should -Be @('a', 'b')
            $Row[0].DkimComment | Should -Be 'https://docs.example'

            $BuiltIn = $Body.Where({ $_.Name -eq 'Google Workspace' -or $_.Name -like 'Google*' })[0]
            $BuiltIn.Source | Should -Be 'BuiltIn'
            $BuiltIn.MxMatch | Should -Not -BeNullOrEmpty
            $BuiltIn.RowKey | Should -BeNullOrEmpty
            $BuiltIn.OverridesBuiltIn | Should -BeFalse
        } finally {
            Remove-MailProvider -Name 'Microsoft 365' -Force
        }
    }

    It 'does not flag a custom provider with a new name as an override' {
        Add-MailProvider -Name 'Test Custom Filter' -MxMatch 'mx\.testfilter\.example' | Out-Null
        try {
            $Row = @((Invoke-ListMailProviders -Request ([pscustomobject]@{ Query = @{}; Headers = @{} })).Body).Where({ $_.Name -eq 'Test Custom Filter' })
            $Row[0].OverridesBuiltIn | Should -BeFalse
        } finally {
            Remove-MailProvider -Name 'Test Custom Filter' -Force
        }
    }
}
