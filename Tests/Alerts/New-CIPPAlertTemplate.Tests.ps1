BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:SavedRoot = $env:CIPPRootPath
    $env:CIPPRootPath = $RepoRoot

    function Get-CIPPMicrosoftFirstPartyApp { param($AppId) }

    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/New-CIPPAlertTemplate.ps1')
}

AfterAll {
    $env:CIPPRootPath = $script:SavedRoot
}

Describe 'New-CIPPAlertTemplate audit log alerts' {
    It 'keeps the changed properties, the actions taken and the location for <_>' -ForEach 'Add service principal.', 'Remove service principal.' {
        $Properties = @([pscustomobject]@{ Name = 'AccountEnabled'; NewValue = '[true]'; OldValue = '[]' })
        $Data = [pscustomobject]@{
            Operation              = $_
            ObjectId               = 'Contoso App'
            UserId                 = 'admin@contoso.com'
            ModifiedProperties     = $Properties
            CIPPModifiedProperties = ConvertTo-Json -InputObject $Properties -Compress
            CIPPLocationInfo       = '{"CountryOrRegion":"NL","City":"Amsterdam"}'
        }

        $Result = New-CIPPAlertTemplate -Format 'json' -Data $Data -ActionResults 'Disabled admin@contoso.com' -CIPPURL 'https://cipp.example' -Tenant 'contoso.onmicrosoft.com'

        $Result.html | Should -BeLike 'Contoso App has been * by admin@contoso.com.*<td>AccountEnabled</td>*actions have been taken: Disabled admin@contoso.com*<td>Amsterdam</td>*'
    }
}
