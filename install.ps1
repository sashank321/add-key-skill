# Installs the add-key skill for Claude Code, Codex and Antigravity. Run again after updating.
#   -NoRules  do not add the "use add-key" line to each tool's global instructions
param([switch]$NoRules)
$ErrorActionPreference = 'Stop'

$source = Join-Path $PSScriptRoot 'add-key'
$rule = 'Need an API key or token? Use the `add-key` skill; never ask me to paste it in chat.'
$tools = @(
    @{ name = 'Claude Code'; home = '.claude'; skills = '.claude\skills';        rules = '.claude\CLAUDE.md' }
    @{ name = 'Codex';       home = '.codex';  skills = '.agents\skills';        rules = '.codex\AGENTS.md' }
    @{ name = 'Antigravity'; home = '.gemini'; skills = '.gemini\config\skills'; rules = '.gemini\GEMINI.md' }
)

$found = 0
foreach ($tool in $tools) {
    if (-not (Test-Path (Join-Path $env:USERPROFILE $tool.home))) { "skipped   $($tool.name) (not installed)"; continue }
    $found++
    $dest = Join-Path $env:USERPROFILE "$($tool.skills)\add-key"
    $null = New-Item -ItemType Directory -Force $dest
    Copy-Item (Join-Path $source '*') $dest -Force
    "installed $($tool.name): $dest"

    if ($NoRules) { continue }
    $file = Join-Path $env:USERPROFILE $tool.rules
    $text = if (Test-Path $file) { [IO.File]::ReadAllText($file) } else { '' }
    if ($text -notmatch 'add-key') {
        [IO.File]::AppendAllText($file, "$(if ($text) { "`r`n`r`n" })$rule`r`n")
        "  added the rule to $file"
    }
}
if (-not $found) { 'No supported tool found. Copy the add-key folder into your tool''s skills folder.' }

$policy = Get-ExecutionPolicy -Scope CurrentUser
if ($policy -in 'Undefined', 'Restricted', 'AllSigned') {
    "NOTE: Windows may block the skill's scripts. To allow local scripts, run: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned"
}
