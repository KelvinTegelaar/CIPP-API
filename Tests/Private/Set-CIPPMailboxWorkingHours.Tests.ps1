# Pester tests for Set-CIPPMailboxWorkingHours: validated days and times go to the mailbox settings app-only.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function New-GraphGetRequest { param($uri, $tenantid, $AsApp) }
    function New-GraphPOSTRequest { param($uri, $tenantid, $type, $body, $AsApp) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $headers, $LogData) }
    function Get-CippException { param($Exception) @{ NormalizedError = "$($Exception.Exception.Message)" } }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Set-CIPPMailboxWorkingHours.ps1')
}

Describe 'Set-CIPPMailboxWorkingHours' {
    BeforeEach {
        Mock New-GraphGetRequest { [pscustomobject]@{ timeZone = 'Pacific Standard Time' } }
        Mock New-GraphPOSTRequest { }
    }

    It 'writes the days in week order with the chosen time zone, app-only' {
        $Result = Set-CIPPMailboxWorkingHours -UserId 'maria@contoso.com' -TenantFilter 'contoso.com' -Days 'Friday', 'Monday' -StartTime '08:30' -EndTime '17:00' -TimeZone 'GMT Standard Time'
        $Result | Should -Be 'Set working hours for maria@contoso.com to Monday, Friday 08:30 to 17:00'
        Should -Invoke New-GraphGetRequest -Times 0 -Exactly
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter {
            $Hours = ($body | ConvertFrom-Json).workingHours
            $type -eq 'PATCH' -and $AsApp -eq $true -and $uri -like '*/users/maria@contoso.com/mailboxSettings' -and
            ($Hours.daysOfWeek -join ',') -eq 'monday,friday' -and $Hours.startTime -eq '08:30:00' -and $Hours.endTime -eq '17:00:00' -and $Hours.timeZone.name -eq 'GMT Standard Time'
        }
    }

    It 'uses the mailbox time zone when none is given' {
        $null = Set-CIPPMailboxWorkingHours -UserId 'maria@contoso.com' -TenantFilter 'contoso.com' -Days 'monday' -StartTime '09:00' -EndTime '17:00'
        Should -Invoke New-GraphPOSTRequest -Times 1 -Exactly -ParameterFilter { ($body | ConvertFrom-Json).workingHours.timeZone.name -eq 'Pacific Standard Time' }
    }

    It 'refuses a bad day or time without calling Graph' {
        { Set-CIPPMailboxWorkingHours -UserId 'maria@contoso.com' -TenantFilter 'contoso.com' -Days 'monday', 'someday' -StartTime '09:00' -EndTime '17:00' } | Should -Throw '*Working hours need*'
        { Set-CIPPMailboxWorkingHours -UserId 'maria@contoso.com' -TenantFilter 'contoso.com' -Days 'monday' -StartTime '9am' -EndTime '17:00' } | Should -Throw '*Working hours need*'
        Should -Invoke New-GraphPOSTRequest -Times 0 -Exactly
    }
}
