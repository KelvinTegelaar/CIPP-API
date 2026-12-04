BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function New-GraphBulkRequest { param($Requests, $tenantid, $asapp, $Version, $NoPaginateIds) }
    function New-GraphGetRequest { param($uri, $tenantid, $AsApp, [switch]$Stream) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Search-CIPPBecSignIn.ps1')
    $script:Start = [datetime]::new(2026, 9, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
    $script:End = [datetime]::new(2026, 10, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
}

Describe 'Search-CIPPBecSignIn' {
    It 'reads a 30-day period as five 7-day slices in one batch, edge to edge' {
        Mock New-GraphBulkRequest { foreach ($Request in $Requests) { [pscustomobject]@{ id = $Request.id; status = 200; body = [pscustomobject]@{ value = @() } } } }
        $null = Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "userId eq 'u1'" -StartDate $script:Start -EndDate $script:End -Select 'ipAddress' -AsApp $false
        Should -Invoke New-GraphBulkRequest -Times 1 -Exactly -ParameterFilter {
            $Urls = @($Requests.url)
            $Urls.Count -eq 5 -and $asapp -eq $false -and -not $NoPaginateIds -and
            $Urls[0] -eq "auditLogs/signIns?`$filter=userId eq 'u1' and createdDateTime ge 2026-09-01T00:00:00Z and createdDateTime lt 2026-09-08T00:00:00Z&`$top=999&`$select=ipAddress" -and
            $Urls[4] -match 'createdDateTime ge 2026-09-29T00:00:00Z and createdDateTime lt 2026-10-01T00:00:00Z' -and
            (@($Requests.id) -join ',') -eq 's0,s1,s2,s3,s4'
        }
    }

    It 'reads only the first page of each slice with -FirstPageOnly' {
        Mock New-GraphBulkRequest { foreach ($Request in $Requests) { [pscustomobject]@{ id = $Request.id; status = 200; body = [pscustomobject]@{ value = @() } } } }
        $null = Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter 'status/errorCode eq 0' -StartDate $script:End.AddDays(-7) -EndDate $script:End -SliceHours 24 -FirstPageOnly
        Should -Invoke New-GraphBulkRequest -Times 1 -Exactly -ParameterFilter { @($Requests).Count -eq 7 -and (@($NoPaginateIds) -join ',') -eq 's0,s1,s2,s3,s4,s5,s6' }
    }

    It 'returns the rows newest first and flags a slice Graph stopped paging' {
        Mock New-GraphBulkRequest {
            @(
                [pscustomobject]@{ id = 's0'; status = 200; body = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'old' }) } }
                [pscustomobject]@{ id = 's4'; status = 200; PagingIncomplete = $true; body = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'new2' }, [pscustomobject]@{ id = 'new1' }) } }
                [pscustomobject]@{ id = 's2'; status = 200; body = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'mid' }) } }
            )
        }
        $Result = Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "userId eq 'u1'" -StartDate $script:Start -EndDate $script:End
        (@($Result.Rows.id) -join ',') | Should -Be 'new2,new1,mid,old'
        $Result.Incomplete | Should -BeTrue
    }

    It 'streams the slices one at a time, newest first, from the beta endpoint' {
        Mock New-GraphBulkRequest { throw 'not batched when streaming' }
        Mock New-GraphGetRequest { [pscustomobject]@{ id = [regex]::Match($uri, 'createdDateTime ge ([0-9-]+)').Groups[1].Value } }
        $Rows = @(Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "userId eq 'u1'" -StartDate $script:Start -EndDate $script:End -Select 'ipAddress' -AsApp $false -Stream)
        (@($Rows.id) -join ',') | Should -Be '2026-09-29,2026-09-22,2026-09-15,2026-09-08,2026-09-01'
        Should -Invoke New-GraphGetRequest -Times 5 -Exactly -ParameterFilter { $Stream -and $AsApp -eq $false -and $tenantid -eq 'contoso.com' -and $uri -like "https://graph.microsoft.com/beta/auditLogs/signIns?`$filter=userId eq 'u1' and *&`$top=999&`$select=ipAddress" }
    }

    It 'asks each slice for one row in one batch first and streams only the slices that have any' {
        Mock New-GraphBulkRequest {
            foreach ($Request in $Requests) {
                $HasRows = $Request.url -match 'ge 2026-09-(08|29)T'
                [pscustomobject]@{ id = $Request.id; status = 200; body = [pscustomobject]@{ value = @(if ($HasRows) { [pscustomobject]@{ id = 'x' } }) } }
            }
        }
        Mock New-GraphGetRequest { [pscustomobject]@{ id = [regex]::Match($uri, 'createdDateTime ge ([0-9-]+)').Groups[1].Value } }
        $Rows = @(Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "userId eq 'u1'" -StartDate $script:Start -EndDate $script:End -Select 'ipAddress' -Stream)
        (@($Rows.id) -join ',') | Should -Be '2026-09-29,2026-09-08'
        Should -Invoke New-GraphBulkRequest -Times 1 -Exactly -ParameterFilter { @($Requests).Count -eq 5 -and @($NoPaginateIds).Count -eq 5 -and @($Requests.url | Where-Object { $_ -match '\$top=1&' }).Count -eq 5 }
    }

    It 'streams a slice whose probe failed' {
        Mock New-GraphBulkRequest { foreach ($Request in $Requests) { [pscustomobject]@{ id = $Request.id; status = 504; body = [pscustomobject]@{ error = [pscustomobject]@{ message = 'Gateway Timeout' } } } } }
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'row' } }
        @(Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "userId eq 'u1'" -StartDate $script:Start -EndDate $script:End -Stream).Count | Should -Be 5
    }

    It 'takes a shorter slice length' {
        Mock New-GraphGetRequest { [pscustomobject]@{ id = [regex]::Match($uri, 'createdDateTime ge ([0-9T:-]+)Z').Groups[1].Value } }
        $Rows = @(Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "servicePrincipalId eq 's1'" -StartDate $script:Start -EndDate $script:Start.AddHours(60) -SliceHours 24 -Stream)
        (@($Rows.id) -join ',') | Should -Be '2026-09-03T00:00:00,2026-09-02T00:00:00,2026-09-01T00:00:00'
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $uri -match 'ge 2026-09-03T00:00:00Z and createdDateTime lt 2026-09-03T12:00:00Z' }
    }

    It 'splits a streamed slice that times out before returning a row, newest half first' {
        Mock New-GraphGetRequest {
            if ($uri -match 'ge 2026-09-01T00:00:00Z and createdDateTime lt 2026-09-02T00:00:00Z') { throw "The request to '$uri' timed out after 100s." }
            [pscustomobject]@{ id = [regex]::Match($uri, 'createdDateTime ge ([0-9T:-]+)Z').Groups[1].Value }
        }
        $Rows = @(Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "servicePrincipalId eq 's1'" -StartDate $script:Start -EndDate $script:Start.AddDays(1) -SliceHours 24 -Stream)
        (@($Rows.id) -join ',') | Should -Be '2026-09-01T12:00:00,2026-09-01T00:00:00'
    }

    It 'does not split a slice that failed after returning rows, or for another reason' {
        Mock New-GraphGetRequest { [pscustomobject]@{ id = 'first page' }; throw "The request to '$uri' timed out after 100s." }
        { @(Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "servicePrincipalId eq 's1'" -StartDate $script:Start -EndDate $script:Start.AddDays(1) -SliceHours 24 -Stream) } | Should -Throw -ExpectedMessage '*timed out*'
        Should -Invoke New-GraphGetRequest -Times 1 -Exactly
        Mock New-GraphGetRequest { throw 'Unsupported Query.' }
        { @(Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "servicePrincipalId eq 's1'" -StartDate $script:Start -EndDate $script:Start.AddDays(1) -SliceHours 24 -Stream) } | Should -Throw -ExpectedMessage 'Unsupported Query.'
        # one call for each search: neither was split
        Should -Invoke New-GraphGetRequest -Times 2 -Exactly -Scope It
    }

    It 'throws when a slice fails, as a single search would' {
        Mock New-GraphBulkRequest { @([pscustomobject]@{ id = 's0'; status = 403; body = [pscustomobject]@{ error = [pscustomobject]@{ message = 'Tenant does not have a premium licence' } } }) }
        { Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "userId eq 'u1'" -StartDate $script:Start -EndDate $script:End } | Should -Throw -ExpectedMessage '*premium licence*'
    }

    It 'does not call Graph for an empty period' {
        Mock New-GraphBulkRequest { throw 'should not be called' }
        (Search-CIPPBecSignIn -TenantFilter 'contoso.com' -Filter "userId eq 'u1'" -StartDate $script:End -EndDate $script:End).Rows.Count | Should -Be 0
    }
}