BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    class HttpResponseContext { [object]$StatusCode; [object]$Body }
    $Accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    if (-not $Accelerators::Get.ContainsKey('HttpStatusCode')) {
        $Accelerators::Add('HttpStatusCode', [System.Net.HttpStatusCode])
    }

    function New-GraphGetRequest { param($uri, $tenantid, $noPagination) }
    function New-CIPPDbRequest { param($TenantFilter, $Type) }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CippErrorStatusCode { param($ErrorRecord) [HttpStatusCode]::InternalServerError }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPSecureScore.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tenant/Administration/Invoke-ListSecureScore.ps1')

    # Graph's shape: every snapshot carries its full controlScores
    function New-Snapshot($Day, $Score) {
        [pscustomobject]@{
            id              = "snap-$Day"
            createdDateTime = "2026-12-$('{0:D2}' -f $Day)T00:00:00Z"
            currentScore    = $Score
            maxScore        = 100
            controlScores   = @([pscustomobject]@{ controlName = 'MFARegistrationV2'; score = 5 })
        }
    }
    function Invoke-SecureScore($Query) {
        (Invoke-ListSecureScore -Request ([pscustomobject]@{ Query = $Query; Headers = @{} }))
    }
}

Describe 'Get-CIPPSecureScore' {
    BeforeEach {
        # Out of order on purpose: neither Graph nor the cache promises newest first
        Mock New-GraphGetRequest { @((New-Snapshot 5 50), (New-Snapshot 7 70), (New-Snapshot 6 60)) }
    }

    It 'returns the newest snapshots first, as many as asked for' {
        $Scores = @(Get-CIPPSecureScore -TenantFilter 'contoso.com' -Top 2)
        $Scores.currentScore | Should -Be @(70, 60)
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $uri -like '*/security/secureScores?$top=2' -and $tenantid -eq 'contoso.com' }
    }

    It 'keeps only the selected fields, and the newest snapshot whole with -LatestFull' {
        $Scores = @(Get-CIPPSecureScore -TenantFilter 'contoso.com' -Top 3 -Select 'createdDateTime', 'currentScore', 'maxScore' -LatestFull)
        $Scores[0].controlScores | Should -Not -BeNullOrEmpty
        @($Scores[1].PSObject.Properties.Name) | Should -Be @('createdDateTime', 'currentScore', 'maxScore')
        @($Scores[2].PSObject.Properties.Name) | Should -Be @('createdDateTime', 'currentScore', 'maxScore')
    }

    It 'trims every snapshot without -LatestFull' {
        $Scores = @(Get-CIPPSecureScore -TenantFilter 'contoso.com' -Top 3 -Select 'currentScore')
        @($Scores.ForEach({ $_.PSObject.Properties.Name }) | Sort-Object -Unique) | Should -Be @('currentScore')
    }

    It 'reads the cache with -UseReportDB and never calls Graph' {
        Mock New-CIPPDbRequest { @((New-Snapshot 1 10), (New-Snapshot 2 20), (New-Snapshot 3 30)) }
        $Scores = @(Get-CIPPSecureScore -TenantFilter 'contoso.com' -Top 2 -UseReportDB)
        $Scores.currentScore | Should -Be @(30, 20)
        Should -Invoke New-CIPPDbRequest -Times 1 -Exactly -ParameterFilter { $Type -eq 'SecureScore' }
        Should -Invoke New-GraphGetRequest -Times 0
    }
}

Describe 'Invoke-ListSecureScore' {
    BeforeEach {
        Mock New-GraphGetRequest { @((New-Snapshot 5 50), (New-Snapshot 7 70), (New-Snapshot 6 60)) }
    }

    It 'returns the page''s shape in one Graph call: the newest whole, the history trimmed' {
        $Response = Invoke-SecureScore @{ tenantFilter = 'contoso.com'; top = '3'; select = 'createdDateTime, currentScore,maxScore'; latestFull = 'true' }
        $Response.StatusCode | Should -Be 200
        $Response.Body.Results.currentScore | Should -Be @(70, 60, 50)
        $Response.Body.Results[0].controlScores | Should -Not -BeNullOrEmpty
        @($Response.Body.Results[1].PSObject.Properties.Name) | Should -Be @('createdDateTime', 'currentScore', 'maxScore')
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
    }

    It 'defaults to the last 7 snapshots with every field' {
        $Response = Invoke-SecureScore @{ tenantFilter = 'contoso.com' }
        $Response.Body.Results.Count | Should -Be 3
        $Response.Body.Results[2].controlScores | Should -Not -BeNullOrEmpty
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $uri -like '*$top=7' }
    }

    It 'refuses AllTenants, a missing tenant and an out-of-range top' -ForEach @(
        @{ Query = @{ tenantFilter = 'AllTenants' } }
        @{ Query = @{} }
        @{ Query = @{ tenantFilter = 'contoso.com'; top = '91' } }
    ) {
        (Invoke-SecureScore $Query).StatusCode | Should -Be 400
        Should -Invoke New-GraphGetRequest -Times 0
    }

    It 'reports a Graph failure as an error' {
        Mock New-GraphGetRequest { throw 'Forbidden' }
        $Response = Invoke-SecureScore @{ tenantFilter = 'contoso.com' }
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -Be 'Forbidden'
    }
}
