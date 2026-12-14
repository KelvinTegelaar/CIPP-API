Function Invoke-ExecRunBackup {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.AppSettings.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint

    if (@(Test-CIPPAccess -Request $Request -TenantList) -notcontains 'AllTenants') {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::Forbidden
                Body       = [pscustomobject]@{ 'Results' = 'Creating a CIPP backup requires access to all tenants.' }
            })
    }

    $StatusCode = [HttpStatusCode]::OK
    try {
        $CSVfile = New-CIPPBackup -BackupType 'CIPP' -Headers $Request.Headers
        $body = [pscustomobject]@{
            'Results' = @{
                resultText = 'Created backup'
                state      = 'success'
            }
            backup    = $CSVfile.BackupData
        } | ConvertTo-Json -Depth 5 -Compress

        Write-LogMessage -headers $Request.Headers -API $APINAME -message 'Created CIPP backup' -Sev 'Info'

    } catch {
        $StatusCode = [HttpStatusCode]::InternalServerError
        $body = [pscustomobject]@{
            'Results' = @(
                @{
                    resultText = 'Failed to create backup'
                    state      = 'error'
                }
            )
        } | ConvertTo-Json -Depth 5 -Compress
        Write-LogMessage -headers $Request.Headers -API $APINAME -message 'Failed to create CIPP backup' -Sev 'Error' -LogData (Get-CippException -Exception $_)
    }
    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $body
        })

}
