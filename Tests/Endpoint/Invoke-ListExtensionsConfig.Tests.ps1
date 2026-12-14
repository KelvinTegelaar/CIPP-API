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
    function Get-CIPPAzDataTableEntity { @{ config = ($script:StoredConfig | ConvertTo-Json -Depth 10 -Compress) } }
    function Get-CIPPFeatureFlag { @{ Enabled = $false } }
    . "$PSScriptRoot/../../Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/CIPP/Extensions/Invoke-ListExtensionsConfig.ps1"
}

Describe 'Invoke-ListExtensionsConfig' {
    It 'returns a marker instead of every password field the settings form has' {
        $Extensions = Get-Content -LiteralPath "$PSScriptRoot/../../../frontend/src/data/Extensions.json" -Raw | ConvertFrom-Json
        # Pax8.clientId is an identifier shown masked, not a secret; API keys are never stored in the settings row.
        $Names = @($Extensions.SettingOptions | Where-Object { $_.type -eq 'password' -and $_.name -ne 'Pax8.clientId' -and $_.name -notlike '*.APIKey' } | ForEach-Object name | Select-Object -Unique)
        $script:StoredConfig = @{}
        foreach ($Name in $Names) {
            $Extension, $Field = $Name -split '\.'
            $script:StoredConfig[$Extension] = @{ Enabled = $true; $Field = 'placeholder-value-1' }
        }

        $Response = Invoke-ListExtensionsConfig -Request @{} 6>&1

        ($Response | ConvertTo-Json -Depth 10) | Should -Not -Match 'placeholder-value-1'
        foreach ($Name in $Names) {
            $Extension, $Field = $Name -split '\.'
            @($Response)[-1].Body.$Extension.$Field | Should -Be 'SentToKeyVault' -Because $Name
        }
        $Names.Count | Should -BeGreaterThan 2
    }

    It 'leaves a value that was never set empty' {
        $script:StoredConfig = @{ PWPush = @{ Enabled = $true; DefaultPassphrase = '' } }

        (Invoke-ListExtensionsConfig -Request @{}).Body.PWPush.DefaultPassphrase | Should -BeNullOrEmpty
    }
}
