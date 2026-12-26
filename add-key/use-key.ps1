# Runs a command with vault keys set as environment variables, and masks them in its output.
# Usage: use-key.ps1 -Name A_KEY,B_KEY { command }
# The command can see this script's variables, so they carry an __ak prefix to avoid clashing with its own.
param(
    [Parameter(Mandatory)][Alias('Name')][string[]]$__akNames,
    [Parameter(Mandatory, Position = 0)][Alias('Command')][scriptblock]$__akCommand
)
$ErrorActionPreference = 'Stop'
$__akValues = @{}
$__akBefore = @{}
foreach ($__akKey in ($__akNames -split ',')) {
    if ($__akKey -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw "'$__akKey' is not a valid key name." }
    $__akFile = Join-Path $env:USERPROFILE ".add-key\keys\$__akKey.key"
    if (-not (Test-Path $__akFile)) { throw "$__akKey is not in the vault. Add it with add-key.ps1." }
    try { $__akSealed = ConvertTo-SecureString ([IO.File]::ReadAllText($__akFile)) }
    catch { throw "$__akKey cannot be read (damaged, or saved by another account). Add it again with add-key.ps1." }
    $__akValues[$__akKey] = (New-Object Net.NetworkCredential('', $__akSealed)).Password
}

function Hide-Key([string]$Text) {
    # Longest first, so a key that contains another is masked whole.
    foreach ($secret in ($__akValues.Values | Sort-Object Length -Descending)) {
        $Text = $Text.Replace($secret, '***')
        # Tables cut long values short, so mask the start of a key too.
        if ($secret.Length -gt 12) { $Text = $Text.Replace($secret.Substring(0, 12), '***') }
    }
    $Text
}

try {
    foreach ($__akKey in @($__akValues.Keys)) {
        $__akBefore[$__akKey] = [Environment]::GetEnvironmentVariable($__akKey)
        [Environment]::SetEnvironmentVariable($__akKey, $__akValues[$__akKey])
    }
    $ErrorActionPreference = 'Continue'  # a program writing to stderr is not a failure
    # *>&1 catches every stream, including Write-Host. Out-String formats objects before masking.
    & $__akCommand *>&1 |
        ForEach-Object { if ($_ -is [Management.Automation.ErrorRecord]) { "$_" } else { $_ } } |
        Out-String -Stream -Width 4096 |
        ForEach-Object { Hide-Key $_ }
} catch {
    throw (Hide-Key "$_")
} finally {
    foreach ($__akKey in @($__akBefore.Keys)) { [Environment]::SetEnvironmentVariable($__akKey, $__akBefore[$__akKey]) }
}
