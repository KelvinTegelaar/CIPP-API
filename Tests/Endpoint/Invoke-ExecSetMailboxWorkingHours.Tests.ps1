# Pester tests for Invoke-ExecSetMailboxWorkingHours: the picker values reach the mailbox function as plain strings.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $FunctionPath = Get-ChildItem -Path (Join-Path $RepoRoot 'Modules') -Recurse -Filter 'Invoke-ExecSetMailboxWorkingHours.ps1' -File | Select-Object -First 1 -ExpandProperty FullName

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }
    $Accelerators = [PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not ('HttpStatusCode' -as [type])) { $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode]) }

    function Set-CIPPMailboxWorkingHours { param($UserId, $TenantFilter, [string[]]$Days, $StartTime, $EndTime, $TimeZone, $Headers, $APIName) }
    . $FunctionPath
}

Describe 'Invoke-ExecSetMailboxWorkingHours' {
    It 'unwraps picker options before setting the working hours' {
        Mock Set-CIPPMailboxWorkingHours { 'Set working hours' }
        $Body = [pscustomobject]@{
            tenantFilter = 'contoso.com'
            user         = 'maria@contoso.com'
            Days         = @([pscustomobject]@{ label = 'Monday'; value = 'Monday' }, 'Friday')
            StartTime    = [pscustomobject]@{ label = '08:30'; value = '08:30' }
            EndTime      = '17:00'
        }
        $Response = Invoke-ExecSetMailboxWorkingHours -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecSetMailboxWorkingHours' }; Headers = @{}; Body = $Body })
        $Response.StatusCode | Should -Be 200
        Should -Invoke Set-CIPPMailboxWorkingHours -Times 1 -Exactly -ParameterFilter {
            $UserId -eq 'maria@contoso.com' -and $TenantFilter -eq 'contoso.com' -and ($Days -join ',') -eq 'Monday,Friday' -and $StartTime -eq '08:30' -and $EndTime -eq '17:00'
        }
    }

    It 'returns the failure message as an error' {
        Mock Set-CIPPMailboxWorkingHours { throw 'Working hours need work days' }
        $Body = [pscustomobject]@{ tenantFilter = 'contoso.com'; user = 'maria@contoso.com' }
        $Response = Invoke-ExecSetMailboxWorkingHours -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecSetMailboxWorkingHours' }; Headers = @{}; Body = $Body })
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Working hours need*'
    }
}
