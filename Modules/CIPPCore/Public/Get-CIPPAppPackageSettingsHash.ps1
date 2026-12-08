function Get-CIPPAppPackageSettingsHash {
    <#
    .SYNOPSIS
        Fingerprints the settings of an uploaded package in an application template.
    .DESCRIPTION
        The hash is stored in the Intune app's notes as [cfg:<hash>] next to the package marker, so a
        redeploy can tell a changed setting (detection rule, commands, version) from an unchanged app.
        A setting added to the template must be added to the field list here.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Config
    )

    $Fields = @(
        'description', 'publisher', 'displayVersion', 'installCommandLine', 'uninstallCommandLine'
        'detectionType', 'msiProductCode', 'msiProductVersion', 'registryKeyPath', 'registryValueName', 'registryValue'
        'detectionPath', 'detectionFile', 'fileVersion', 'detectionScript', 'check32BitOn64System', 'enforceSignatureCheck', 'runAs32Bit'
        'architectures', 'returnCodes', 'allowAvailableUninstall', 'minimumSupportedWindowsRelease'
        'runAsAccount', 'deviceRestartBehavior', 'maxRunTimeInMinutes', 'largeIcon', 'largeIconType'
        'primaryBundleId', 'primaryBundleVersion', 'includedApps', 'ignoreVersionDetection', 'minimumMacOS', 'preInstallScript', 'postInstallScript'
    )
    $Text = [System.Text.StringBuilder]::new()
    foreach ($Field in $Fields) {
        # Select fields are stored as { label, value }
        $Values = foreach ($Value in @($Config.$Field)) { "$($Value.value ?? $Value)" }
        $null = $Text.Append($Field).Append('=').Append($Values -join ',').Append("`n")
    }
    $Hash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Text.ToString()))
    return [System.Convert]::ToHexString($Hash, 0, 8)
}
