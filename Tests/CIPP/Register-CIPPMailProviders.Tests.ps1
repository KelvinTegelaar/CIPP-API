BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')
    $DnsHealth = Get-ChildItem (Join-Path $RepoRoot 'Modules/DNSHealth') -Directory | Sort-Object Name -Descending | Select-Object -First 1
    Import-Module (Join-Path $DnsHealth.FullName 'DNSHealth.psd1') -Force

    function Get-CIPPTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter, $Property) }
    function Write-LogMessage { param($API, $tenant, $message, $sev) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Register-CIPPMailProviders.ps1')

    function Get-CustomNames { @((Get-MailProvider).Where({ $_.Source -eq 'Custom' }).Name) }
}

AfterAll { Remove-Module DNSHealth -ErrorAction SilentlyContinue }

Describe 'Register-CIPPMailProviders' {
    BeforeEach {
        $script:CIPPMailProviderMemo = $null
        foreach ($Name in (Get-CustomNames)) { Remove-MailProvider -Name $Name -Force }
        $script:Rows = @(
            [pscustomobject]@{ PartitionKey = 'MailProviders'; RowKey = 'r1'; Name = 'Contoso Gateway'; MxMatch = 'mx\.contoso\.example'; SpfInclude = 'spf.contoso.example'; SpfMatch = ''; SpfReplace = '[]'; Selectors = '["sel1","sel2"]'; MinimumSelectorPass = 2; MxComment = ''; SpfComment = ''; DkimComment = 'https://docs.contoso.example' }
        )
        Mock Get-CIPPAzDataTableEntity { $script:Rows }
        Mock Write-LogMessage { }
    }

    It 'adds the stored providers to DNSHealth' {
        Register-CIPPMailProviders
        $Provider = @(Get-MailProvider -Name 'Contoso Gateway')[0]
        $Provider.Source | Should -Be 'Custom'
        $Provider.Selectors | Should -Be @('sel1', 'sel2')
        $Provider.MinimumSelectorPass | Should -Be 2
        $Provider._DkimComment | Should -Be 'https://docs.contoso.example'
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly -ParameterFilter { $Filter -eq "PartitionKey eq 'MailProviders'" -and $Property -contains 'RowKey' -and $Property -contains 'PartitionKey' }
    }

    It 'removes custom providers that are no longer stored' {
        Add-MailProvider -Name 'Deleted Elsewhere' -MxMatch 'mx\.gone\.example' | Out-Null
        Register-CIPPMailProviders
        Get-CustomNames | Should -Be @('Contoso Gateway')
    }

    It 'reads the table once within the memo window' {
        Register-CIPPMailProviders
        Register-CIPPMailProviders
        Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -Exactly
    }

    It '-Force reads the table again and applies changes' {
        Register-CIPPMailProviders
        $script:Rows = @()
        Register-CIPPMailProviders -Force
        Should -Invoke Get-CIPPAzDataTableEntity -Times 2 -Exactly
        Get-CustomNames | Should -BeNullOrEmpty
    }

    It 'keeps detection on the loaded providers and logs when the table read fails' {
        Register-CIPPMailProviders
        $script:CIPPMailProviderMemo = $null
        Mock Get-CIPPAzDataTableEntity { throw 'table unavailable' }
        { Register-CIPPMailProviders } | Should -Not -Throw
        Get-CustomNames | Should -Be @('Contoso Gateway')
        @(Get-MailProvider -Name 'Microsoft 365').Count | Should -Be 1
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -like '*using the built-in list*' }
    }

    It 'skips and logs a stored row DNSHealth rejects, adding the rest' {
        $script:Rows = @(
            $script:Rows[0]
            [pscustomobject]@{ PartitionKey = 'MailProviders'; RowKey = 'r2'; Name = 'Broken'; MxMatch = '(unclosed' }
        )
        Register-CIPPMailProviders
        Get-CustomNames | Should -Be @('Contoso Gateway')
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -like 'Skipped a custom mail provider*' }
    }
}
