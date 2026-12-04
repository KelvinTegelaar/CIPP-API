BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function Search-CIPPBecSignIn { param($TenantFilter, $Filter, $StartDate, $EndDate, $Select, $SliceHours, [switch]$FirstPageOnly) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/BEC/Get-CIPPBecColleagueSample.ps1')
}

Describe 'Get-CIPPBecColleagueSample' {
    It 'samples members from one-day slices, first page only, leaving out the investigated user, guests and CIPP' {
        Mock Search-CIPPBecSignIn {
            [pscustomobject]@{ Rows = @(
                    [pscustomobject]@{ userId = 'victim'; userPrincipalName = 'victim@contoso.com'; userType = 'member' }
                    [pscustomobject]@{ userId = 'guest'; userPrincipalName = 'g@fabrikam.com'; userType = 'guest' }
                    [pscustomobject]@{ userId = 'svc'; userPrincipalName = 'cipp-service@contoso.com'; userType = 'member' }
                    [pscustomobject]@{ userId = 'c1'; userPrincipalName = 'a@contoso.com'; userType = 'member' }
                    [pscustomobject]@{ userId = 'c1'; userPrincipalName = 'a@contoso.com'; userType = 'member' }
                    [pscustomobject]@{ userId = 'c2'; userPrincipalName = 'b@contoso.com'; userType = 'member' }
                ) }
        }
        $Picked = @(Get-CIPPBecColleagueSample -TenantFilter 'contoso.com' -ExcludeUserId 'victim' -StartDate ([datetime]::UtcNow.AddDays(-7)))
        ($Picked | Sort-Object) -join ',' | Should -Be 'c1,c2'
        Should -Invoke Search-CIPPBecSignIn -Times 1 -Exactly -ParameterFilter { $SliceHours -eq 24 -and $FirstPageOnly -and $Filter -eq 'status/errorCode eq 0' }
    }
}
