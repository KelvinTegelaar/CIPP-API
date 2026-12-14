function Get-GradientToken {
    param(
        $Configuration
    )
    if ($Configuration.vendorKey) {
        $partnerApiKey = Get-ExtensionAPIKey -Extension 'Gradient'
        $VendorKey = if ($Configuration.vendorKey -eq 'SentToKeyVault') { Get-ExtensionAPIKey -Extension 'GradientVendorKey' } else { $Configuration.vendorKey }
        $authorizationToken = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$($VendorKey):$($partnerApiKey)"))

        $headers = [hashtable]@{
            'Accept'         = 'application/json'
            'GRADIENT-TOKEN' = $authorizationToken
        }

        try {
            return [hashtable]$headers
        } catch {
            return $false
        }
    } else {
        return $false
    }
}
