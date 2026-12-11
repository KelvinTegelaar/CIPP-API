function ConvertTo-CIPPAlertEscalation {
    <#
    .SYNOPSIS
        Validates an alert's severity escalation settings and returns them as the JSON stored on the alert.
    .DESCRIPTION
        Takes { WindowHours, Steps: [{ Count, Severity, PsaTicketPriority }] } as posted by the alert form. Keeps up to ten steps
        with a count of 2 or more and a known severity, and holds the window between MinimumHours and 720 hours
        (the 30 days of alert run history). Returns an empty string when nothing valid is left.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Escalation,
        # The shortest window that can hold two occurrences, e.g. the run interval of a scripted alert.
        [double]$MinimumHours = 1
    )

    if ($Escalation -is [string]) {
        $Escalation = try { $Escalation | ConvertFrom-Json -ErrorAction Stop } catch { $null }
    }
    if (-not $Escalation) { return '' }

    $Steps = @(foreach ($Step in @($Escalation.Steps)) {
            $Count = 0
            $Severity = [string]($Step.Severity.value ?? $Step.Severity)
            if ([int]::TryParse([string]$Step.Count, [ref]$Count) -and $Count -ge 2 -and $Severity -in 'Informational', 'Low', 'Medium', 'High', 'Critical') {
                $Kept = [ordered]@{ Count = $Count; Severity = $Severity }
                $PsaPriority = [string]($Step.PsaTicketPriority.value ?? $Step.PsaTicketPriority)
                if ($PsaPriority) { $Kept.PsaTicketPriority = $PsaPriority }
                $Kept
            }
        }) | Sort-Object -Property { $_.Count } | Select-Object -First 10
    if (-not $Steps) { return '' }

    $Window = 0.0
    if (-not [double]::TryParse([string]$Escalation.WindowHours, [cultureinfo]::InvariantCulture, [ref]$Window)) { $Window = 24 }
    $Floor = [Math]::Max(1, [Math]::Ceiling($MinimumHours))
    $Window = [Math]::Min(720, [Math]::Max($Floor, [Math]::Ceiling($Window)))

    return ConvertTo-Json -InputObject ([ordered]@{ WindowHours = [int]$Window; Steps = @($Steps) }) -Compress -Depth 5
}
