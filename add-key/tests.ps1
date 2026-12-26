# Failure tests for add-key. Uses dummy keys only and removes them afterwards. Run: tests.ps1
$skill = $PSScriptRoot
$root = Join-Path $env:TEMP "addkey-tests-$(Get-Random)"
$null = New-Item -ItemType Directory $root, "$root\cwd", "$root\elsewhere"
$startLocation = Get-Location
$startCwd = [Environment]::CurrentDirectory
Set-Location $root\cwd
[Environment]::CurrentDirectory = "$root\elsewhere"

. "$skill\add-key.ps1" -ProjectDir $root
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$global:answer = $true
function Confirm-Choice($Message) { $global:answer }
# Error box: answers with the queued choices, then the safe first button.
$global:picks = @(); $global:offered = @()
function Show-Notice($Title, $Message, $Buttons) {
    $global:offered = $Buttons
    if (-not $global:picks) { return $Buttons[0] }
    $pick, $global:picks = $global:picks
    $pick
}

$global:pass = 0; $global:fail = @()
function Test($Label, [scriptblock]$Body) {
    [IO.File]::AppendAllText("$env:TEMP\addkey-tests.log", "$Label`r`n")
    try { $ok = & $Body } catch { $ok = $false; $why = " ($($_.Exception.Message))" }
    if ($ok -eq $true) { $global:pass++ } else { $global:fail += "$Label$why" }
}
function New-Dir($Leaf, [switch]$Git) {
    $d = "$root\$Leaf"
    $null = [IO.Directory]::CreateDirectory($d)
    if ($Git) { git -C $d init -q }
    $d
}
function Read-Env($d) { [IO.File]::ReadAllText("$d\.env") }
function Submit($KeyName, $Value, $Where, $Dir) {
    $global:in = @{ name = $KeyName; value = $Value; where = $Where }
    $global:out = $null
    $null = Show-KeyForm -OnShown {
        $nameBox.Text = $in.name; $keyBox.Text = $in.value
        @{ vault = $vaultOption; envfile = $envOption; user = $userOption }[$in.where].Checked = $true
        if ($Dir) { $folder.Path = $Dir }
        $save.PerformClick()
        $global:out = if ($form.Tag) { $form.Tag } else { "NOTSAVED $($status.Text)" }
        if (-not $form.Tag) { $cancel.PerformClick() }
    }
    "$global:out"
}
$k = 'ADDKEY_TEST_KEY'
$v = 'dummy-value-0123456789'
function Use-Key([scriptblock]$Body) { & "$skill\use-key.ps1" -Name $k $Body }

try {
    # --- input ---
    foreach ($bad in '', '1ABC', 'A B', 'A=B', '..\x', 'PATH', 'NODE_OPTIONS', 'CON', 'nul', 'COM1') {
        Test "name '$bad' rejected" { [bool](Test-KeyInput $bad $v) }
    }
    foreach ($bad in '', "ab`ncd", "ab`tcd") { Test "value '$bad' cannot be overridden" { [bool](Test-KeyInput $k $bad) } }
    foreach ($odd in 'abcd efgh', "abcd'efgh", "abcdefgh$([char]0x200B)", "$k=abcdefgh") {
        Test "value '$odd' asks, then saves if accepted" { $global:answer = $false; $no = Submit $k $odd vault; $global:answer = $true; $yes = Submit $k $odd vault; $no -like 'NOTSAVED*' -and $yes -like 'SAVED*' }
    }
    Test 'very short key asks first' { $global:answer = $false; $r = Submit $k 'abc' vault; $global:answer = $true; $r -like 'NOTSAVED*' }

    # --- vault ---
    Test 'vault round trip' { $null = Submit $k $v vault; (Use-Key { $env:ADDKEY_TEST_KEY.Length }) -eq "$($v.Length)" }
    Test 'declining replace keeps old key' { $global:answer = $false; $null = Submit $k 'other-value-123' vault; $global:answer = $true; (Use-Key { $env:ADDKEY_TEST_KEY.Length }) -eq "$($v.Length)" }
    Test 'corrupt vault file: not reported saved' { [IO.File]::WriteAllText("$VaultDir\$k.key", 'garbage'); -not (Test-KeyExists $root $k vault) }
    Test 'corrupt vault file: clear message' { try { Use-Key { 1 }; $false } catch { "$_" -like '*add-key*' } }
    Test 'runner rejects a path as a name' { try { & "$skill\use-key.ps1" -Name '..\x' { 1 }; $false } catch { "$_" -like '*not a valid*' } }

    # --- runner ---
    Save-VaultKey $k $v
    Test 'masks every stream' { $o = (Use-Key { $s = $env:ADDKEY_TEST_KEY; $s; Write-Host $s; Write-Warning $s; Write-Error $s; $VerbosePreference = 'Continue'; Write-Verbose $s; cmd /c "echo $s 1>&2"; [pscustomobject]@{ a = $s } }) -join "`n"; -not $o.Contains($v) -and $o.Contains('***') }
    Test 'env cleared after exit inside command' { $null = Use-Key { exit 0 }; -not $env:ADDKEY_TEST_KEY }
    Test 'env cleared after error' { try { Use-Key { throw 'x' } } catch {}; -not $env:ADDKEY_TEST_KEY }
    Test 'earlier env value restored' { $env:ADDKEY_TEST_KEY = 'before'; $null = Use-Key { 1 }; $r = $env:ADDKEY_TEST_KEY -eq 'before'; $env:ADDKEY_TEST_KEY = $null; $r }
    Test 'exit code passed through' { $null = Use-Key { cmd /c 'exit 7' }; $LASTEXITCODE -eq 7 }

    # --- .env ---
    Test 'envfile: other lines and export kept' { $d = New-Dir keep; [IO.File]::WriteAllText("$d\.env", "# note`r`nOTHER=1`r`nexport $k=old`r`n"); $null = Submit $k $v envfile $d; $t = Read-Env $d; $t.Contains('# note') -and $t.Contains('OTHER=1') -and $t.Contains("export $k=$v") -and -not $t.Contains('old') }
    Test 'envfile: # and $ are quoted' { $d = New-Dir quote; $null = Submit $k 'abc#def$ghi123' envfile $d; (Read-Env $d).Contains("$k='abc#def`$ghi123'") }
    Test 'envfile: folder with [brackets]' { $d = New-Dir 'app[1]' -Git; (Submit $k $v envfile $d) -like 'SAVED*' -and (Read-Env $d).Contains($v) }
    Test 'envfile: relative folder goes to the right place' { $d = "$root\cwd\rel"; $null = [IO.Directory]::CreateDirectory($d); $o = & powershell -NoProfile -Command "Set-Location '$root\cwd'; & '$skill\add-key.ps1' -Check $k -ProjectDir rel" ; [IO.File]::WriteAllText("$d\.env", "$k=abc"); (& "$skill\add-key.ps1" -Check $k -ProjectDir rel) -like '*envfile*' }
    Test 'envfile: missing folder refused' { (Submit $k $v envfile "$root\nope") -like 'NOTSAVED*' }
    Test 'envfile: tracked .env refused' { $d = New-Dir tracked -Git; [IO.File]::WriteAllText("$d\.env", 'A=1'); git -C $d add -f .env; (Submit $k $v envfile $d) -like 'NOTSAVED*' -and -not (Read-Env $d).Contains($v) }
    Test 'envfile: !.env rule is overridden' { $d = New-Dir negated -Git; [IO.File]::WriteAllText("$d\.gitignore", "!.env`n"); $null = Submit $k $v envfile $d; git -C $d check-ignore -q .env; $LASTEXITCODE -eq 0 }
    Test 'envfile: broken git refuses' { $d = New-Dir broken; $null = [IO.Directory]::CreateDirectory("$d\.git"); (Submit $k $v envfile $d) -like 'NOTSAVED*' -and -not (Test-Path "$d\.env") }
    Test 'envfile: read-only file left intact' { $d = New-Dir ro; [IO.File]::WriteAllText("$d\.env", 'A=1'); Set-ItemProperty "$d\.env" IsReadOnly $true; $r = Submit $k $v envfile $d; Set-ItemProperty "$d\.env" IsReadOnly $false; $r -like 'NOTSAVED*' -and (Read-Env $d) -eq 'A=1' }
    Test 'envfile: locked file left intact, no leftovers' { $d = New-Dir locked; [IO.File]::WriteAllText("$d\.env", 'A=1'); $h = [IO.File]::Open("$d\.env", 'Open', 'Read', 'None'); try { $r = Submit $k $v envfile $d } finally { $h.Close() }; $r -like 'NOTSAVED*' -and (Read-Env $d) -eq 'A=1' -and @(Get-ChildItem -Force $d).Count -eq 1 }

    # --- overrides after a failed save ---
    function New-Tracked($Leaf) { $d = New-Dir $Leaf -Git; [IO.File]::WriteAllText("$d\.env", 'A=1'); git -C $d add -f .env; $d }
    Test 'override: tracked .env, Save anyway' { $d = New-Tracked o1; $global:picks = @('Save anyway'); $r = Submit $k $v envfile $d; $r -like 'SAVED*override=yes' -and (Read-Env $d).Contains($v) }
    Test 'override: use vault instead' { $d = New-Tracked o2; $global:picks = @('Use vault instead'); $r = Submit $k $v envfile $d; $r -like 'SAVED*target=vault' -and -not (Read-Env $d).Contains($v) }
    Test 'override: try again, then go back' { $d = New-Tracked o3; $global:picks = @('Try again', 'Go back'); $r = Submit $k $v envfile $d; $r -like 'NOTSAVED*' -and -not $global:picks }
    Test 'override: no Save anyway for a locked file' { $d = New-Dir o4; [IO.File]::WriteAllText("$d\.env", 'A=1'); $h = [IO.File]::Open("$d\.env", 'Open', 'Read', 'None'); try { $null = Submit $k $v envfile $d } finally { $h.Close() }; $global:offered -notcontains 'Save anyway' -and $global:offered -contains 'Use vault instead' }

    # --- manual override in the terminal ---
    function Read-Host { param($Prompt, [switch]$AsSecureString) if ($AsSecureString) { ConvertTo-SecureString $global:typed -AsPlainText -Force } else { $global:reply } }
    Test 'manual: saves to vault' { Remove-Item -LiteralPath "$VaultDir\$k.key" -ErrorAction SilentlyContinue; $Name = $k; $Target = 'vault'; $global:typed = $v; "$(Invoke-Manual)" -like 'SAVED*' }
    Test 'manual: says no to replacing' { $Name = $k; $Target = 'vault'; $global:typed = $v; $global:reply = 'n'; "$(Invoke-Manual)" -eq 'CANCELLED' }
    Test 'manual: tracked .env needs a yes' { $d = New-Tracked o5; $Name = $k; $Target = 'envfile'; $ProjectDir = $d; $global:typed = $v; $global:reply = 'n'; $no = "$(Invoke-Manual)"; $global:reply = 'y'; $yes = "$(Invoke-Manual)"; $no -like 'NOT SAVED*' -and $yes -like 'SAVED*override=yes' }
    Test 'manual: output never holds the key' { $Name = $k; $Target = 'vault'; $global:typed = $v; $global:reply = 'y'; -not "$(Invoke-Manual)".Contains($v) }

    # --- Windows variable and window ---
    Test 'user variable saved' { $null = Submit $k $v user; [Environment]::GetEnvironmentVariable($k, 'User') -eq $v }
    Test 'closing the window saves nothing' { (Show-KeyForm -OnShown { $form.Close() }) -eq 'CANCELLED' }
} finally {
    Remove-Item -LiteralPath "$VaultDir\$k.key" -ErrorAction SilentlyContinue
    [Environment]::SetEnvironmentVariable($k, $null, 'User')
    Set-Location $startLocation
    [Environment]::CurrentDirectory = $startCwd
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
"passed: $global:pass  failed: $($global:fail.Count)"
$global:fail | ForEach-Object { "  FAIL $_" }
