function Get-NinjaOneToken {
    [CmdletBinding()]
    param (
        $Configuration,
        $WebSession
    )

    $ClientSecret = Get-ExtensionAPIKey -Extension 'NinjaOne' -Address $Configuration.Instance

    $body = @{
        grant_type    = 'client_credentials'
        client_id     = $Configuration.ClientId
        client_secret = $ClientSecret
        scope         = 'monitoring management'
    }

    $SessionParams = if ($WebSession) { @{ WebSession = $WebSession } } else { @{} }

    try {

        $token = Invoke-RestMethod @SessionParams -Uri "https://$($Configuration.Instance -replace '/ws','')/ws/oauth/token" -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded'
    } catch {
        $Message = if ($_.ErrorDetails.Message) {
            Get-NormalizedError -Message $_.ErrorDetails.Message
        } else {
            $_.Exception.message
        }
        Write-LogMessage -Message $Message -sev Error -API 'NinjaOne'
    }
    return $token

}
