function Register-CIPPMailProviders {
    <#
    .SYNOPSIS
        Loads the custom mail providers saved under Settings > DNS into DNSHealth for this worker.
    .DESCRIPTION
        Removes custom providers no longer stored, then adds or updates the stored ones. The table is read at most
        once a minute per worker unless -Force is given. A failed read leaves detection on the providers already loaded.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param([switch]$Force)

    $Now = [datetime]::UtcNow
    if (-not $Force -and $script:CIPPMailProviderMemo -and $script:CIPPMailProviderMemo -gt $Now) { return }
    # Set before the read so a failing table is retried once a minute, not on every domain
    $script:CIPPMailProviderMemo = $Now.AddSeconds(60)

    try {
        $Table = Get-CIPPTable -tablename Config
        $Rows = @(Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'MailProviders'" -Property PartitionKey, RowKey, Name, MxMatch, SpfInclude, SpfMatch, SpfReplace, Selectors, MinimumSelectorPass, MxComment, SpfComment, DkimComment)
        $Stored = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        $Providers = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($Row in $Rows) {
            if (-not $Row.Name) { continue }
            [void]$Stored.Add([string]$Row.Name)
            $Providers.Add(@{
                    Name                = [string]$Row.Name
                    MxMatch             = [string]$Row.MxMatch
                    SpfInclude          = [string]$Row.SpfInclude
                    SpfMatch            = [string]$Row.SpfMatch
                    SpfReplace          = @(if ($Row.SpfReplace) { [CIPP.CippJson]::ConvertFromJson([string]$Row.SpfReplace) })
                    Selectors           = @(if ($Row.Selectors) { [CIPP.CippJson]::ConvertFromJson([string]$Row.Selectors) })
                    MinimumSelectorPass = if ($null -ne $Row.MinimumSelectorPass) { [int]$Row.MinimumSelectorPass } else { 1 }
                    MxComment           = [string]$Row.MxComment
                    SpfComment          = [string]$Row.SpfComment
                    DkimComment         = [string]$Row.DkimComment
                })
        }

        foreach ($Provider in @(Get-MailProvider)) {
            if ($Provider.Source -eq 'Custom' -and -not $Stored.Contains([string]$Provider.Name)) {
                Remove-MailProvider -Name $Provider.Name -Force
            }
        }
        if ($Providers.Count -gt 0) {
            $AddErrors = $null
            $null = Add-MailProvider -Provider $Providers.ToArray() -Force -ErrorAction SilentlyContinue -ErrorVariable AddErrors
            foreach ($AddError in $AddErrors) {
                # -ErrorVariable also collects exceptions Add-MailProvider caught itself
                if ($AddError.Exception -isnot [Microsoft.PowerShell.Commands.WriteErrorException]) { continue }
                Write-LogMessage -API 'MailProviders' -tenant 'Global' -message "Skipped a custom mail provider: $($AddError.Exception.Message)" -sev 'Warning'
            }
        }
    } catch {
        Write-LogMessage -API 'MailProviders' -tenant 'Global' -message "Could not load custom mail providers, using the built-in list: $($_.Exception.Message)" -sev 'Warning'
    }
}
