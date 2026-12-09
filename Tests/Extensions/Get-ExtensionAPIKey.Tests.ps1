BeforeAll {
    function Get-CippKeyVaultName { 'vault' }
    function Get-CippKeyVaultSecret { param($VaultName, $Name, [switch]$AsPlainText) $script:Reads.Add($Name); $script:Store[$Name] }
    . "$PSScriptRoot/../../Modules/CippExtensions/Public/Extension Functions/Get-ExtensionAPIKey.ps1"
    $script:StorageSettings = @{ AzureWebJobsStorage = $env:AzureWebJobsStorage; NonLocalHostAzurite = $env:NonLocalHostAzurite }
    $env:AzureWebJobsStorage = $null
    $env:NonLocalHostAzurite = $null
}

AfterAll {
    foreach ($Name in $script:StorageSettings.Keys) { [System.Environment]::SetEnvironmentVariable($Name, $script:StorageSettings[$Name]) }
    Remove-Item 'env:Ext_PesterKey', 'env:Ext_PesterKey_Address' -ErrorAction SilentlyContinue
}

Describe 'Get-ExtensionAPIKey' {
    BeforeEach {
        Remove-Item 'env:Ext_PesterKey', 'env:Ext_PesterKey_Address' -ErrorAction SilentlyContinue
        $script:Reads = [System.Collections.Generic.List[string]]::new()
        $script:Store = @{ PesterKey = 'placeholder-key-1' }
    }

    It 'reads the key store once while the address <Name>' -ForEach @(
        @{ Name = 'stays the same'; Address = @{ Address = 'https://one.contoso.com' } }
        @{ Name = 'is not passed'; Address = @{} }
    ) {
        Get-ExtensionAPIKey -Extension 'PesterKey' @Address | Should -Be 'placeholder-key-1'
        $script:Store.PesterKey = 'placeholder-key-2'

        Get-ExtensionAPIKey -Extension 'PesterKey' @Address | Should -Be 'placeholder-key-1'
        $script:Reads.Count | Should -Be 1
    }

    It 'reads the key again when another worker saved a new address with a new key' {
        $null = Get-ExtensionAPIKey -Extension 'PesterKey' -Address 'https://one.contoso.com'
        $script:Store.PesterKey = 'placeholder-key-2'

        Get-ExtensionAPIKey -Extension 'PesterKey' -Address 'https://two.contoso.com' | Should -Be 'placeholder-key-2'
        Get-ExtensionAPIKey -Extension 'PesterKey' -Address 'https://two.contoso.com' | Should -Be 'placeholder-key-2'
        $script:Reads.Count | Should -Be 2
    }

    It 'is given the saved address by every reader that sends its key to one' {
        # These keys only ever go to a fixed vendor address.
        $FixedAddress = 'GitHub', 'CyberDrainManagedBaselines', 'Gradient', 'GradientVendorKey', 'Sherweb', 'SherwebSubscriptionKey', 'Pax8', 'AppPackageStorage'
        $Files = Get-ChildItem "$PSScriptRoot/../../Modules" -Filter '*.ps1' -Recurse | Select-String -Pattern 'Get-ExtensionAPIKey -Extension' -List | ForEach-Object Path
        $Readers = 0
        $Problems = foreach ($File in Get-Item $Files) {
            $Ast = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)
            foreach ($Call in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Get-ExtensionAPIKey' }, $true)) {
                $Readers++
                $Elements = $Call.CommandElements
                $Extension = for ($i = 0; $i -lt $Elements.Count; $i++) { if ($Elements[$i].ParameterName -eq 'Extension') { $Elements[$i + 1] } }
                if ($Extension -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $FixedAddress -contains $Extension.Value) { continue }
                if ($Elements.ParameterName -notcontains 'Address') { '{0}:{1} {2}' -f $File.Name, $Call.Extent.StartLineNumber, $Extension.Extent.Text }
            }
        }

        $Readers | Should -BeGreaterThan 15
        $Problems | Should -BeNullOrEmpty
    }
}
