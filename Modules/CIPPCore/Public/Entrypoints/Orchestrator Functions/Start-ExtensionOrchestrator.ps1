function Start-ExtensionOrchestrator {
    <#
    .SYNOPSIS
        Start the Extension Orchestrator
    .FUNCTIONALITY
        Entrypoint
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $Table = Get-CIPPTable -TableName Extensionsconfig
    $ExtensionConfig = (Get-CIPPAzDataTableEntity @Table).config
    if ($ExtensionConfig -and (Test-Json -Json $ExtensionConfig)) {
        $Configuration = ($ExtensionConfig | ConvertFrom-Json)
    } else {
        $Configuration = @{}
    }

    Write-Information 'Started Scheduler for Extensions'

    # NinjaOne Extension
    if ($Configuration.NinjaOne.Enabled -eq $true) {
        if ($PSCmdlet.ShouldProcess('Invoke-NinjaOneOrgMapping')) {
            try {
                Invoke-NinjaOneOrgMapping -NameOnly | Out-Null
            } catch {
                Write-LogMessage -API 'NinjaOneAutoMap' -message "NinjaOne background AutoMap failed: $($_.Exception.Message)" -Sev 'Error'
            }
        }
        if ($PSCmdlet.ShouldProcess('Invoke-NinjaOneExtensionScheduler')) {
            Invoke-NinjaOneExtensionScheduler
        }
    }

    if ($Configuration.HaloPSA.Enabled -eq $true) {
        if ($PSCmdlet.ShouldProcess('Invoke-HaloAutoMap')) {
            try {
                Invoke-HaloAutoMap -CIPPMapping (Get-CIPPTable -TableName CippMapping) | Out-Null
            } catch {
                Write-LogMessage -API 'HaloAutoMap' -message "HaloPSA background AutoMap failed: $($_.Exception.Message)" -Sev 'Error'
            }
        }
    }

    if ($Configuration.Syncro.Enabled -eq $true) {
        if ($PSCmdlet.ShouldProcess('Invoke-SyncroAutoMap')) {
            try {
                Invoke-SyncroAutoMap -CIPPMapping (Get-CIPPTable -TableName CippMapping) | Out-Null
            } catch {
                Write-LogMessage -API 'SyncroAutoMap' -message "Syncro background AutoMap failed: $($_.Exception.Message)" -Sev 'Error'
            }
        }
    }

    # After Halo, so tenants it just mapped can chain through to their Hudu company in the same run
    if ($Configuration.Hudu.Enabled -eq $true) {
        if ($PSCmdlet.ShouldProcess('Invoke-HuduAutoMap')) {
            try {
                Invoke-HuduAutoMap -CIPPMapping (Get-CIPPTable -TableName CippMapping) | Out-Null
            } catch {
                Write-LogMessage -API 'HuduAutoMap' -message "Hudu background AutoMap failed: $($_.Exception.Message)" -Sev 'Error'
            }
        }
    }
}
