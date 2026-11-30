# The mail provider rule picker lists what DNSHealth can detect, custom providers included, plus Unknown.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    $DnsHealth = Get-ChildItem (Join-Path $RepoRoot 'Modules/DNSHealth') -Directory | Sort-Object Name -Descending | Select-Object -First 1
    Import-Module (Join-Path $DnsHealth.FullName 'DNSHealth.psd1') -Force
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Settings/Invoke-ListMailProviders.ps1')
}

AfterAll { Remove-Module DNSHealth -ErrorAction SilentlyContinue }

Describe 'Invoke-ListMailProviders' {
    It 'lists every DNSHealth provider plus Unknown, as an array' {
        $Response = Invoke-ListMailProviders -Request ([pscustomobject]@{ Query = @{}; Headers = @{} })
        $Response.StatusCode | Should -Be ([System.Net.HttpStatusCode]::OK)
        $Names = @($Response.Body.Name)
        $Names | Should -Contain 'Microsoft 365'
        $Names | Should -Contain 'Barracuda Email Gateway Defense'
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
}
