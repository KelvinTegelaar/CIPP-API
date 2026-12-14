function Start-CIPPLegacyInfrastructureEmailTimer {
    <#
    .SYNOPSIS
    Daily email telling an instance on the legacy Function App infrastructure it is no longer supported.
    .DESCRIPTION
    Sends the notice from Get-CIPPLegacyInfrastructureNotice to the notification email address. Does
    nothing on the new infrastructure, on local dev, or when no notification address is configured.
    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $Notice = Get-CIPPLegacyInfrastructureNotice
    if (-not $Notice) { return }

    if ($PSCmdlet.ShouldProcess('Start-CIPPLegacyInfrastructureEmailTimer', 'Send the unsupported infrastructure email')) {
        $HTMLContent = "<p>$($Notice.Alert)</p><p><a href=`"$($Notice.link)`">Open the migration guide</a></p><p>This email is sent every day until the instance is migrated.</p>"
        Send-CIPPAlert -Type 'email' -Title 'Your CIPP instance is no longer supported' -HTMLContent $HTMLContent -TenantFilter 'Global' -APIName 'Legacy Infrastructure Notice'
    }
}
