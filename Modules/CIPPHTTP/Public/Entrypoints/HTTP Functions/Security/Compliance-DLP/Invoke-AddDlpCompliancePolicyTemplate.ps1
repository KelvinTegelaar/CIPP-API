Function Invoke-AddDlpCompliancePolicyTemplate {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Security.DlpCompliancePolicy.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $GUID = (New-Guid).GUID

        $Source = if ($Request.Body.PowerShellCommand) {
            $Request.Body.PowerShellCommand | ConvertFrom-Json
        } else {
            ConvertTo-Json -InputObject $Request.Body -Depth 50 -Compress | ConvertFrom-Json
        }

        # A policy that is pending deletion can't be redeployed, so templating it would only capture an
        # undeployable snapshot - reject rather than store it.
        if (($Source.Mode ?? '') -eq 'PendingDeletion') {
            throw [System.ArgumentException]::new("DLP policy '$($Source.Name ?? $Source.name)' is pending deletion and cannot be saved as a template.")
        }

        $Clean = ConvertTo-CIPPDlpPolicyParams -Source $Source -ErrorAction Stop

        # Capture the policy's detection rules into RuleParams so the template carries the actual
        # DLP logic (sensitive info types, severity, notifications) rather than just the policy shell.
        # The list endpoint surfaces these as AssociatedRules; a policy can have more than one.
        $AssociatedRules = @($Source.AssociatedRules) | Where-Object { $_ }
        if ($AssociatedRules.Count -gt 0) {
            $RuleParams = foreach ($Rule in $AssociatedRules) {
                $RuleClean = ConvertTo-CIPPDlpRuleParams -Source $Rule
                $RuleClean.Remove('Policy') | Out-Null  # added at deploy time, not stored
                [pscustomobject]$RuleClean
            }
            $Clean['RuleParams'] = @($RuleParams)
        } elseif ($Source.RuleParams) {
            $Clean['RuleParams'] = @(foreach ($Rule in @($Source.RuleParams)) {
                    if (-not $Rule) { continue }
                    $RuleClean = ConvertTo-CIPPDlpRuleParams -Source $Rule -KeepDefaults
                    $RuleClean.Remove('Policy') | Out-Null
                    [pscustomobject]$RuleClean
                })
        }

        $Ordered = [ordered]@{
            name     = $Clean['Name'] ?? $Source.Name ?? $Source.name
            comments = $Source.Comment ?? $Source.comments
        }
        foreach ($k in $Clean.Keys) {
            if ($Ordered.Contains($k)) { continue }
            $Ordered[$k] = $Clean[$k]
        }

        $JSON = ([pscustomobject]$Ordered | ConvertTo-Json -Depth 50)
        $Table = Get-CippTable -tablename 'templates'
        $Table.Force = $true
        Add-CIPPAzDataTableEntity @Table -Entity @{
            JSON         = "$JSON"
            RowKey       = "$GUID"
            PartitionKey = 'DlpCompliancePolicyTemplate'
        }
        $Result = "Successfully created DLP Compliance Policy Template: $($Ordered['name']) with GUID $GUID"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Info'
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "Failed to create DLP Compliance Policy Template: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'Global' -message $Result -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{Results = $Result }
        })

}
