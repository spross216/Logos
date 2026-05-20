<#
.SYNOPSIS
    Pattern extraction, expansion, and generation for PowerShell codebases.
.PARAMETER Analyze
    Analyze .ps1/.psm1 files and extract patterns to patterns.json via Claude.
.PARAMETER Expand
    Hydrate patterns from patterns.json into Logos.psd1.
.PARAMETER Generate
    Replace @template comments in a file with expanded template bodies.
.PARAMETER Path
    Target path for Analyze or Generate. Default: current directory.
.PARAMETER Pattern
    Pattern name to expand, or "All" to expand every pattern.
.PARAMETER Runtime
    Overridable DI container. Defaults to New-Runtime.
#>

[CmdletBinding(DefaultParameterSetName = 'Analyze')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Analyze')]
    [switch]$Analyze,

    [Parameter(Mandatory, ParameterSetName = 'Generate')]
    [switch]$Generate,

    [Parameter(Mandatory, ParameterSetName = 'Expand')]
    [switch]$Expand,

    [string]$Path = '.',

    [Parameter(ParameterSetName = 'Expand')]
    [string]$Pattern = 'All',

    [hashtable]$Runtime = $null
)

# ─── DI Factory ───────────────────────────────────────────────────────────────

function New-Runtime {
    return @{
        InvokeAi   = { param([string]$Prompt) $Prompt | claude.exe -p }
        ReadFile   = { param([string]$Path) Get-Content -Path $Path -Raw }
        ReadLines  = { param([string]$Path) @(Get-Content -Path $Path) }
        WriteFile  = { param([string]$Path, [string]$Content) Set-Content -Path $Path -Value $Content -NoNewline }
        ReadJson   = { param([string]$Path) Get-Content -Path $Path -Raw | ConvertFrom-Json }
        ImportPsd1 = {
            param([string]$Path)
            if (-not (Test-Path $Path) -or (Get-Item $Path).Length -eq 0) { return $null }
            Import-PowerShellDataFile -Path $Path
        }
    }
}

# ─── Pure Functions ───────────────────────────────────────────────────────────

function Merge-Patterns {
    param($Existing, $New)
    $merged = @{}
    if ($null -ne $Existing) {
        foreach ($key in $Existing.Keys) { $merged[$key] = $Existing[$key] }
    }
    foreach ($entry in $New) {
        $merged[$entry.Name] = @{
            Parameters = $entry.Parameters
            Template   = $entry.Template
        }
    }
    return $merged
}

function ConvertTo-Psd1String {
    param([hashtable]$Data)
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('@{')
    foreach ($key in $Data.Keys) {
        $entry = $Data[$key]
        [void]$sb.AppendLine("    $key = @{")
        [void]$sb.AppendLine("        Parameters = $(ConvertTo-Psd1Value $entry.Parameters)")
        [void]$sb.AppendLine("        Template   = @'")
        [void]$sb.Append($entry.Template)
        if (-not $entry.Template.EndsWith("`n")) { [void]$sb.AppendLine() }
        [void]$sb.AppendLine("'@")
        [void]$sb.AppendLine('    }')
    }
    [void]$sb.AppendLine('}')
    return $sb.ToString()
}

function ConvertTo-Psd1Value {
    param($Value)
    if ($null -eq $Value) { return '$null' }
    if ($Value -is [array]) {
        return "@('" + ($Value -join "', '") + "')"
    }
    if ($Value -is [hashtable]) {
        $pairs = foreach ($k in $Value.Keys) { "'$k' = '$($Value[$k])'" }
        return if ($pairs) { "@{ $($pairs -join '; ') }" } else { '@{}' }
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $pairs = foreach ($prop in $Value.PSObject.Properties) { "'$($prop.Name)' = '$($prop.Value)'" }
        return if ($pairs) { "@{ $($pairs -join '; ') }" } else { '@{}' }
    }
    return "'$Value'"
}

function Expand-Templates {
    param([string[]]$Lines, [hashtable]$Templates)
    $result = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        if ($line -match '^\s*#\s*@template\s+name=(\S+)') {
            $name = $Matches[1]
            if ($Templates.ContainsKey($name)) {
                $result.Add($Templates[$name].Template)
                continue
            }
        }
        $result.Add($line)
    }
    return $result.ToArray()
}

# ─── Orchestrations ───────────────────────────────────────────────────────────

function Invoke-Analyze {
    param([string]$Path)
    $prompt  = & $Script:Runtime.ReadFile "$PSScriptRoot\AI\pattern-extraction.md"
    $context = "Analyze all .ps1 and .psm1 files under '$Path' recursively. Save the JSON body to: '$PSScriptRoot\Patterns\patterns.json'"
    & $Script:Runtime.InvokeAi "$prompt`n$context"
}

function Invoke-Expand {
    param([string]$Pattern)
    $patterns = & $Script:Runtime.ReadJson "$PSScriptRoot\Patterns\patterns.json"
    $selected = if ($Pattern -eq 'All') {
        @($patterns)
    } else {
        @($patterns | Where-Object { $_.Name -eq $Pattern })
    }
    $existing = & $Script:Runtime.ImportPsd1 "$PSScriptRoot\Patterns\Logos.psd1"
    $merged   = Merge-Patterns -Existing $existing -New $selected
    $content  = ConvertTo-Psd1String $merged
    & $Script:Runtime.WriteFile "$PSScriptRoot\Patterns\Logos.psd1" $content
}

function Invoke-Generate {
    param([string]$Path)
    $templates = & $Script:Runtime.ImportPsd1 "$PSScriptRoot\Patterns\Logos.psd1"
    $lines     = & $Script:Runtime.ReadLines $Path
    $result    = Expand-Templates -Lines $lines -Templates $templates
    & $Script:Runtime.WriteFile $Path ($result -join [System.Environment]::NewLine)
}

# ─── Entry Point ──────────────────────────────────────────────────────────────

if ($null -eq $Runtime) { $Script:Runtime = New-Runtime } else { $Script:Runtime = $Runtime }

switch ($PSCmdlet.ParameterSetName) {
    'Analyze'  { Invoke-Analyze -Path $Path }
    'Expand'   { Invoke-Expand -Pattern $Pattern }
    'Generate' { Invoke-Generate -Path $Path }
}
