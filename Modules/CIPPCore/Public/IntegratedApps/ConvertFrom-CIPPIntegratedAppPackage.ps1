function ConvertFrom-CIPPIntegratedAppPackage {
    <#
    .SYNOPSIS
        Reads an uploaded custom app package and returns its details.
    .DESCRIPTION
        Accepts a Teams / Microsoft 365 app package (.zip with manifest.json) or an Office add-in manifest (.xml), as
        base64 or a data URL. Returns @{ Base64; Custom } where Custom holds manifestId, version, title, manifestType
        and fileName. Throws an ArgumentException that says what is wrong with the file.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Package,
        [string]$FileName,
        [string]$DisplayName
    )

    $PackageBase64 = $Package -replace '^data:[^;,]*(;base64)?,', ''
    $Manifest = $null
    $PackageError = $null
    $ManifestType = 'Teams'
    try {
        $Bytes = [Convert]::FromBase64String($PackageBase64)
        if ($Bytes.Length -gt 4MB) { $PackageError = 'The app package is larger than 4 MB.' }
        $Text = [System.Text.Encoding]::UTF8.GetString($Bytes, 0, [Math]::Min($Bytes.Length, 64)).TrimStart([char]0xFEFF).TrimStart()
        if ($Text.StartsWith('<')) {
            # An Office add-in manifest (.xml), deployed through Exchange Online.
            $ManifestType = 'OfficeXml'
            $Xml = [System.Xml.XmlDocument]::new()
            $Xml.XmlResolver = $null
            $Xml.LoadXml([System.Text.Encoding]::UTF8.GetString($Bytes).TrimStart([char]0xFEFF))
            $Manifest = [PSCustomObject]@{
                id      = $Xml.DocumentElement['Id'].InnerText
                version = $Xml.DocumentElement['Version'].InnerText
                name    = [PSCustomObject]@{ short = $Xml.DocumentElement['DisplayName'].GetAttribute('DefaultValue') }
                sso     = $null -ne $Xml.SelectSingleNode("//*[local-name()='WebApplicationInfo']")
            }
        } else {
            $Stream = [System.IO.MemoryStream]::new($Bytes)
            $Zip = [System.IO.Compression.ZipArchive]::new($Stream, [System.IO.Compression.ZipArchiveMode]::Read)
            try {
                $Entry = $Zip.GetEntry('manifest.json')
                if ($Entry) {
                    $Reader = [System.IO.StreamReader]::new($Entry.Open())
                    try { $Manifest = $Reader.ReadToEnd() | ConvertFrom-Json -Depth 20 } finally { $Reader.Dispose() }
                }
            } finally {
                $Zip.Dispose()
            }
        }
    } catch {
        $PackageError = 'The file is not a valid app package (.zip) or Office add-in manifest (.xml).'
    }
    if (-not $PackageError -and (-not $Manifest.id -or -not $Manifest.version)) {
        $PackageError = if ($ManifestType -eq 'OfficeXml') { 'The add-in manifest needs an Id and a Version.' } else { 'The app package needs a manifest.json at its root with an id and a version (a Teams or Microsoft 365 app package).' }
    }
    if (-not $PackageError -and $Manifest.sso) {
        $PackageError = 'This Outlook add-in uses single sign-on. Microsoft only installs those through the admin center by an admin of the customer tenant, not through partner access. Install it in each tenant from the Microsoft 365 admin center (Settings > Integrated apps), or ask the vendor for a Teams / Microsoft 365 app package (.zip).'
    }
    if ($PackageError) { throw [System.ArgumentException]::new($PackageError) }

    @{
        Base64 = $PackageBase64
        Custom = [ordered]@{
            manifestId   = "$($Manifest.id)"
            version      = "$($Manifest.version)"
            title        = "$($Manifest.name.short ?? $DisplayName)"
            manifestType = $ManifestType
            fileName     = "$($FileName ? $FileName : 'app.zip')"
        }
    }
}
