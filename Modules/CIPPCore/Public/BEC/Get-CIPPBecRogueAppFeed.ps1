function Get-CIPPBecRogueAppFeed {
    <#
    .SYNOPSIS
        Returns the CIPP rogue-application catalog (Config/MaliciousApps.json) keyed by lowercase appId.
    .DESCRIPTION
        The catalog is memoised per worker for an hour, so bulk BEC and NHI runs do not re-read the file
        for every user or app. A catalog that cannot be read returns an empty set rather than failing the run.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param()

    $Now = (Get-Date).ToUniversalTime()
    if ($script:CippBecRogueAppMemo -and $script:CippBecRogueAppMemo.Expires -gt $Now) {
        return $script:CippBecRogueAppMemo.Feed
    }

    $Apps = @{}
    try {
        $CippApps = @((Get-Content -Path (Join-Path $env:CIPPRootPath 'Config\MaliciousApps.json') -ErrorAction Stop | ConvertFrom-Json).applications)
        foreach ($App in $CippApps) {
            if (-not $App.appId) { continue }
            $Apps[([string]$App.appId).ToLowerInvariant()] = [pscustomobject]@{
                Name        = $App.name
                Description = $App.description
                Categories  = @($App.categories)
                Tags        = @($App.tags)
                References  = @($App.references)
            }
        }
    } catch {
        Write-Information "BEC rogue app catalog: could not load MaliciousApps.json: $($_.Exception.Message)"
    }

    $Result = [pscustomobject]@{
        Apps  = $Apps
        Count = $Apps.Count
    }
    if ($Apps.Count -gt 0) { $script:CippBecRogueAppMemo = @{ Feed = $Result; Expires = $Now.AddHours(1) } }
    return $Result
}
