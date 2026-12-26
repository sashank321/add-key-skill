# Asks for an API key in a masked window and saves it.
# The key is never written to output, so it never reaches the chat.
param(
    [string]$Name = '',
    [ValidateSet('vault', 'envfile', 'user')]
    [string]$Target = 'vault',
    [string]$ProjectDir = (Get-Location).Path,
    [string]$Purpose = '',     # what the key is for and where to get it
    [string[]]$Check = @(),    # only report where these names are saved
    [switch]$Manual            # hidden prompt in the terminal instead of the window
)

$ErrorActionPreference = 'Stop'
$VaultDir = Join-Path $env:USERPROFILE '.add-key\keys'
# .NET file calls ignore PowerShell's current folder, so make the path absolute first.
$ProjectDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ProjectDir)

# Overwriting one of these would break Windows, or change what programs run.
$Reserved = 'PATH', 'PATHEXT', 'TEMP', 'TMP', 'HOME', 'HOMEPATH', 'HOMEDRIVE', 'USERPROFILE',
    'USERNAME', 'APPDATA', 'LOCALAPPDATA', 'SYSTEMROOT', 'WINDIR', 'COMSPEC', 'PSMODULEPATH', 'ONEDRIVE',
    'NODE_OPTIONS', 'PYTHONPATH', 'PYTHONSTARTUP', 'PYTHONHOME', 'GIT_SSH_COMMAND', 'JAVA_TOOL_OPTIONS'

function Test-KeyInput([string]$KeyName, [string]$Value) {
    if ($KeyName -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { return 'Name: use letters, numbers and _ only, not starting with a number.' }
    if ($Reserved -contains $KeyName) { return "$KeyName is a system variable. Choose another name." }
    if ($KeyName -match '^(CON|PRN|AUX|NUL|COM\d|LPT\d)$') { return "$KeyName is a reserved Windows name. Choose another." }
    if (-not $Value) { return 'Paste the key.' }
    if ($Value -match '[\x00-\x1F\x7F\x85\u2028\u2029]') { return 'The key has a line break or control character. Copy it again.' }
    return $null
}

# Everything worth a second look before saving. The user can accept each one.
function Get-Concerns([string]$KeyName, [string]$Value, [string]$Dir, [string]$Where) {
    if ($Value -match '\s|["'']') { 'The key has a space or quote in it.' }
    elseif ($Value -match '[^\x21-\x7E]') { 'The key has a hidden or unusual character.' }
    if ($Value -match ('^' + $KeyName + '=')) { 'The key starts with its own name and =.' }
    if ($Value.Length -lt 8) { "This key is only $($Value.Length) characters long." }
    if (Test-KeyExists $Dir $KeyName $Where) { "$KeyName already exists and will be replaced." }
    if ($Where -eq 'user' -and $KeyName -match '^ANTHROPIC_(API_KEY|AUTH_TOKEN)$') {
        "Claude Code will use $KeyName and bill your API account instead of your subscription."
    }
}

function Get-EnvPattern([string]$KeyName) { '^\s*(export\s+)?' + $KeyName + '\s*=' }

function Test-KeyExists([string]$Dir, [string]$KeyName, [string]$Where) {
    if ($KeyName -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { return $false }
    try {
        if ($Where -eq 'user') { return [bool][Environment]::GetEnvironmentVariable($KeyName, 'User') }
        if ($Where -eq 'vault') {
            # A damaged file, or one from another account, counts as missing so it gets replaced.
            $null = ConvertTo-SecureString ([IO.File]::ReadAllText([IO.Path]::Combine($VaultDir, "$KeyName.key")))
            return $true
        }
        $pattern = (Get-EnvPattern $KeyName) + '\s*\S'
        return [bool](@([IO.File]::ReadAllLines([IO.Path]::Combine($Dir, '.env'))) -match $pattern)
    } catch { return $false }
}

# Writes to a temporary file and swaps it in, so a failure never leaves a half-written file.
function Write-Safely([string]$Path, [string]$Text) {
    $temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temp, $Text)  # UTF-8 without BOM
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

# Encrypted with Windows DPAPI: only this Windows account on this PC can read it.
function Save-VaultKey([string]$KeyName, [string]$Value) {
    $null = [IO.Directory]::CreateDirectory($VaultDir)
    $sealed = ConvertTo-SecureString $Value -AsPlainText -Force | ConvertFrom-SecureString
    Write-Safely ([IO.Path]::Combine($VaultDir, "$KeyName.key")) $sealed
}

# Refuses unless git is certain to leave .env out of commits.
function Protect-EnvFile([string]$Dir) {
    $root = $Dir
    while ($root -and -not (Test-Path -LiteralPath ([IO.Path]::Combine($root, '.git')))) { $root = [IO.Path]::GetDirectoryName($root) }
    if (-not $root) { return }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw (New-Object Security.SecurityException 'Git is not installed, so .env cannot be checked.') }
    $ErrorActionPreference = 'Continue'  # judge git by its exit code, not by what it prints
    try {
        $null = git -C $Dir rev-parse --git-dir 2>$null
        if ($LASTEXITCODE -ne 0) { throw (New-Object Security.SecurityException 'Git cannot read this repository, so .env cannot be checked.') }
        if (git -C $Dir ls-files -- .env) { throw (New-Object Security.SecurityException '.env is committed to git here, so the key would be shared.') }
        git -C $Dir check-ignore -q -- .env
        if ($LASTEXITCODE -ne 0) {
            [IO.File]::AppendAllText([IO.Path]::Combine($Dir, '.gitignore'), "`r`n.env`r`n")
            git -C $Dir check-ignore -q -- .env
            if ($LASTEXITCODE -ne 0) { throw (New-Object Security.SecurityException 'Git would still commit .env. Check .gitignore.') }
        }
    } finally { $global:LASTEXITCODE = 0 }
}

function Save-EnvFileKey([string]$Dir, [string]$KeyName, [string]$Value, [switch]$Force) {
    if (-not [IO.Directory]::Exists($Dir)) { throw 'That project folder does not exist.' }
    if (-not $Force) { Protect-EnvFile $Dir }
    $path = [IO.Path]::Combine($Dir, '.env')
    $lines = @()
    if ([IO.File]::Exists($path)) { $lines = @([IO.File]::ReadAllLines($path)) }
    $pattern = Get-EnvPattern $KeyName
    $prefix = if (@($lines -match $pattern) -match '^\s*export\s') { 'export ' } else { '' }
    # Unquoted, many .env readers treat # as a comment and $ as a variable.
    if ($Value -match '[#$\\`\s"'']') { $quote = if ($Value.Contains("'")) { '"' } else { "'" }; $Value = "$quote$Value$quote" }
    $lines = @($lines | Where-Object { $_ -notmatch $pattern }) + "$prefix$KeyName=$Value"
    Write-Safely $path (($lines -join "`r`n") + "`r`n")
    return $path
}

function Save-Key([string]$Where, [string]$Dir, [string]$KeyName, [string]$Value, [switch]$Force) {
    $result = "SAVED name=$KeyName target=$Where"
    if ($Where -eq 'vault') { Save-VaultKey $KeyName $Value }
    elseif ($Where -eq 'user') { [Environment]::SetEnvironmentVariable($KeyName, $Value, 'User') }
    else { $result += " path=$(Save-EnvFileKey $Dir $KeyName $Value -Force:$Force)" }
    if ($Force) { $result += ' override=yes' }
    $result
}

function Get-Theme {
    $setting = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue
    $dark = $setting.AppsUseLightTheme -eq 0
    $theme = @{ dark = $dark }
    $colors = @{
        back = '#FFFFFF', '#1F1E1D'; field = '#F5F4F0', '#2C2B29'; ink = '#1C1C1E', '#F2F1EC'
        muted = '#6B6A66', '#A3A199'; line = '#DEDCD5', '#45433F'; warn = '#B3261E', '#FF8A7A'; accent = '#C15F3C', '#C15F3C'
    }
    foreach ($name in $colors.Keys) { $theme[$name] = [Drawing.ColorTranslator]::FromHtml($colors[$name][[int]$dark]) }
    $theme
}

function Set-WindowLook($Window, [bool]$Dark) {
    if (-not ('AddKey.Native' -as [type])) { return }
    $on = 1
    if ($Dark) { $null = [AddKey.Native]::DwmSetWindowAttribute($Window.Handle, 20, [ref]$on, 4) }
    # Leaves the window out of screenshots and screen sharing.
    $null = [AddKey.Native]::SetWindowDisplayAffinity($Window.Handle, 0x11)
}

# Themed message box. The first button is the safe choice: highlighted, on Enter, and what Esc returns.
function Show-Notice([string]$Title, [string]$Message, [string[]]$Buttons, [scriptblock]$OnShown) {
    $theme = Get-Theme
    $box = New-Object Windows.Forms.Form -Property @{
        Text = 'Add API key'; StartPosition = 'CenterScreen'; BackColor = $theme.back; ForeColor = $theme.ink
        FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; TopMost = $true; KeyPreview = $true
        Font = New-Object Drawing.Font('Segoe UI', 9.75)
    }
    $box.SuspendLayout()
    $box.AutoScaleDimensions = New-Object Drawing.SizeF(96, 96)
    $box.AutoScaleMode = 'Dpi'
    # Panels size themselves to the text, so long messages and scaled screens both fit.
    $box.AutoSize = $true
    $box.AutoSizeMode = 'GrowAndShrink'
    $stack = New-Object Windows.Forms.FlowLayoutPanel -Property @{ FlowDirection = 'TopDown'; WrapContents = $false; AutoSize = $true; AutoSizeMode = 'GrowAndShrink'; Padding = '21,18,21,14' }
    $heading = New-Object Windows.Forms.Label -Property @{ Text = $Title; AutoSize = $true; MaximumSize = '440,0'; UseMnemonic = $false; Font = New-Object Drawing.Font('Segoe UI Semibold', 13) }
    $body = New-Object Windows.Forms.Label -Property @{ Text = $Message; AutoSize = $true; MaximumSize = '440,0'; UseMnemonic = $false; ForeColor = $theme.muted; Margin = '3,10,3,20' }
    $row = New-Object Windows.Forms.FlowLayoutPanel -Property @{ FlowDirection = 'RightToLeft'; AutoSize = $true; AutoSizeMode = 'GrowAndShrink'; MinimumSize = '446,0'; MaximumSize = '446,0' }
    foreach ($label in $Buttons) {
        $button = New-Object Windows.Forms.Button -Property @{ Text = $label; Tag = $label; AutoSize = $true; MinimumSize = '92,34'; FlatStyle = 'Flat'; UseMnemonic = $false }
        $button.FlatAppearance.BorderColor = $theme.line
        if ($label -eq $Buttons[0]) {
            $button.BackColor = $theme.accent
            $button.ForeColor = 'White'
            $button.FlatAppearance.BorderSize = 0
            $box.AcceptButton = $button
        }
        $button.Add_Click({ param($clicked) $box.Tag = $clicked.Tag; $box.Close() })
        $row.Controls.Add($button)
    }
    $stack.Controls.AddRange(@($heading, $body, $row))
    $box.Controls.Add($stack)
    $box.ResumeLayout($true)
    $box.Add_KeyDown({ param($sender, $press) if ($press.KeyCode -eq 'Escape') { $box.Close() } })
    $box.Add_Shown({ $box.Activate(); if ($OnShown) { & $OnShown } })
    Set-WindowLook $box $theme.dark
    $null = $box.ShowDialog()
    if ($box.Tag) { $box.Tag } else { $Buttons[0] }
    $box.Dispose()
}

function Confirm-Choice([string]$Message) {
    (Show-Notice 'Please check' $Message 'Go back', 'Continue') -eq 'Continue'
}

# Manual override: a hidden terminal prompt, for when the window will not open.
function Invoke-Manual {
    $keyName = if ($Name) { $Name } else { (Read-Host 'Variable name').Trim() }
    $secure = Read-Host "Paste $keyName (stays hidden)" -AsSecureString
    $value = (New-Object Net.NetworkCredential('', $secure)).Password.Trim()
    $problem = Test-KeyInput $keyName $value
    if ($problem) { return "NOT SAVED: $problem" }
    foreach ($concern in @(Get-Concerns $keyName $value $ProjectDir $Target)) {
        if ((Read-Host "$concern Continue? (y/N)") -ne 'y') { return 'CANCELLED' }
    }
    try { Save-Key $Target $ProjectDir $keyName $value }
    catch {
        $why = $_.Exception.GetBaseException().Message
        if ($_.Exception.GetBaseException() -isnot [Security.SecurityException] -or (Read-Host "$why Save anyway? (y/N)") -ne 'y') { return "NOT SAVED: $why" }
        try { Save-Key $Target $ProjectDir $keyName $value -Force }
        catch { "NOT SAVED: $($_.Exception.GetBaseException().Message)" }
    }
}

# The window is shown inside this function so the button code can see its controls.
function Show-KeyForm([scriptblock]$OnShown) {
    $theme = Get-Theme
    $back, $field, $ink, $muted = $theme.back, $theme.field, $theme.ink, $theme.muted
    $line, $warn, $accent = $theme.line, $theme.warn, $theme.accent

    $form = New-Object Windows.Forms.Form -Property @{
        Text = 'Add API key'; StartPosition = 'CenterScreen'; BackColor = $back; ForeColor = $ink
        FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; TopMost = $true
        Font = New-Object Drawing.Font('Segoe UI', 9.75)
    }
    $form.SuspendLayout()
    # Coordinates below are for 100% scaling; Windows stretches them on high-DPI screens.
    $form.AutoScaleDimensions = New-Object Drawing.SizeF(96, 96)
    $form.AutoScaleMode = 'Dpi'
    $form.ClientSize = '480,500'

    $small = New-Object Drawing.Font('Segoe UI', 8.75)
    $bold = New-Object Drawing.Font('Segoe UI Semibold', 9.75)
    $mono = New-Object Drawing.Font('Consolas', 11)

    function Add-Control($Type, $Props, $Parent = $form) {
        $control = New-Object "Windows.Forms.$Type" -Property $Props
        $Parent.Controls.Add($control)
        $control
    }
    function Add-Label($Text, $X, $Y, $W, $Color = $muted, $Font = $small) {
        Add-Control Label @{ Text = $Text; Location = "$X,$Y"; Size = "$W,20"; ForeColor = $Color; Font = $Font; UseMnemonic = $false; AutoEllipsis = $true }
    }
    function Add-Box($Y, $W, $Text) {
        $frame = Add-Control Panel @{ Location = "24,$Y"; Size = "$W,36"; BackColor = $field }
        Add-Control TextBox @{ Location = '10,8'; Width = ($W - 20); Text = $Text; Font = $mono; BorderStyle = 'None'; BackColor = $field; ForeColor = $ink } $frame
    }
    function Add-Button($Text, $X, $Y, $W, $H = 36) {
        $button = Add-Control Button @{ Text = $Text; Location = "$X,$Y"; Size = "$W,$H"; FlatStyle = 'Flat'; BackColor = $back; ForeColor = $ink }
        $button.FlatAppearance.BorderColor = $line
        $button
    }
    function Add-Option($Text, $Detail, $Y, $Key) {
        $radio = Add-Control RadioButton @{ Text = $Text; Location = "24,$Y"; Size = '430,22'; Font = $bold; Checked = ($Target -eq $Key); Tag = $Key }
        $note = Add-Label $Detail 41 ($Y + 22) 415
        $note.Tag = $radio
        $note.Add_Click({ param($clicked) $clicked.Tag.Checked = $true })
        $radio
    }

    $null = Add-Label 'Add an API key' 21 16 430 $ink (New-Object Drawing.Font('Segoe UI Semibold', 16))
    $form.Controls[0].Height = 32
    $subtitle = if ($Purpose) { $Purpose } else { 'Paste your key. It never appears in the chat.' }
    $null = Add-Label $subtitle 24 52 432 $muted $form.Font

    $null = Add-Label 'Name' 21 88 200
    $nameBox = Add-Box 108 432 $Name

    $null = Add-Label 'Key' 21 156 200
    $keyBox = Add-Box 176 288 ''
    $keyBox.UseSystemPasswordChar = $true
    $paste = Add-Button 'Paste' 320 176 64
    $reveal = Add-Button 'Show' 392 176 64

    $null = Add-Label 'Save to' 21 226 200
    $vaultOption = Add-Option 'Encrypted vault (recommended)' 'Locked to your Windows account. Your AI assistant loads it.' 248 'vault'
    $envOption = Add-Option "Project .env file" 'Plain text, kept out of git. For apps that read .env.' 296 'envfile'
    $userOption = Add-Option 'Windows environment variable' 'Plain text, visible to every program you run.' 344 'user'

    $folder = @{ Path = $ProjectDir }
    $folderLabel = Add-Label '' 41 392 330
    $browse = Add-Button 'Change' 384 388 72 28

    $status = Add-Label '' 24 424 432 $warn
    $null = Add-Control Panel @{ Location = '24,446'; Size = '432,1'; BackColor = $line }
    $cancel = Add-Button 'Cancel' 248 456 96
    $cancel.DialogResult = 'Cancel'
    $save = Add-Button 'Save key' 352 456 104
    $save.BackColor = $accent
    $save.ForeColor = 'White'
    $save.Font = $bold
    $save.FlatAppearance.BorderSize = 0
    $form.AcceptButton = $save
    $form.CancelButton = $cancel
    $form.ResumeLayout($false)

    function Get-Choice { if ($envOption.Checked) { 'envfile' } elseif ($userOption.Checked) { 'user' } else { 'vault' } }
    function Update-View {
        if (-not $folderLabel) { return }
        $choice = Get-Choice
        $folderLabel.Text = "Folder: $($folder.Path)"
        $folderLabel.Visible = $browse.Visible = $choice -eq 'envfile'
        $exists = Test-KeyExists $folder.Path $nameBox.Text.Trim() $choice
        $status.ForeColor = $muted
        $status.Text = if ($exists) { 'A key with this name is already saved here.' } else { '' }
    }
    function Show-Problem($Message) { $status.ForeColor = $warn; $status.Text = $Message }

    $nameBox.Add_TextChanged({ Update-View })
    foreach ($radio in $vaultOption, $envOption, $userOption) { $radio.Add_CheckedChanged({ Update-View }) }
    $paste.Add_Click({
        try { $keyBox.Text = [Windows.Forms.Clipboard]::GetText().Trim(); $keyBox.Focus() }
        catch { Show-Problem 'The clipboard is busy. Press Ctrl+V instead.' }
    })
    $reveal.Add_Click({
        $keyBox.UseSystemPasswordChar = -not $keyBox.UseSystemPasswordChar
        $reveal.Text = if ($keyBox.UseSystemPasswordChar) { 'Show' } else { 'Hide' }
    })
    $browse.Add_Click({
        $picker = New-Object Windows.Forms.FolderBrowserDialog -Property @{ SelectedPath = $folder.Path }
        try { if ($picker.ShowDialog($form) -eq 'OK') { $folder.Path = $picker.SelectedPath; Update-View } }
        catch { Show-Problem "Could not open the folder: $($_.Exception.Message)" }
    })

    $save.Add_Click({
        try {
            $keyName = $nameBox.Text.Trim()
            $value = $keyBox.Text.Trim()
            $choice = Get-Choice

            $problem = Test-KeyInput $keyName $value
            if ($problem) { Show-Problem $problem; return }
            $concerns = @(Get-Concerns $keyName $value $folder.Path $choice)
            if ($concerns -and -not (Confirm-Choice ($concerns -join "`n`n"))) { return }

            $where = $choice
            $force = $false
            while ($true) {
                try { $form.Tag = Save-Key $where $folder.Path $keyName $value -Force:$force; break }
                catch {
                    $cause = $_.Exception.GetBaseException()
                    $buttons = @('Go back', 'Try again')
                    if ($where -ne 'vault') { $buttons += 'Use vault instead' }
                    if ($where -eq 'envfile' -and $cause -is [Security.SecurityException]) { $buttons += 'Save anyway' }
                    switch (Show-Notice 'Could not save the key' $cause.Message $buttons) {
                        'Try again' { }
                        'Use vault instead' {
                            if ((Test-KeyExists $folder.Path $keyName 'vault') -and -not (Confirm-Choice "$keyName is already in the vault and will be replaced.")) { return }
                            $where = 'vault'
                            $force = $false
                        }
                        'Save anyway' { $force = $true }
                        default { Show-Problem "Not saved: $($cause.Message)"; return }
                    }
                }
            }
        } catch {
            Show-Problem "Not saved: $($_.Exception.Message)"
            return
        }
        # The key is already saved, so a busy clipboard must not turn this into a failure.
        try { if ([Windows.Forms.Clipboard]::GetText().Trim() -eq $value) { [Windows.Forms.Clipboard]::Clear() } } catch {}
        $keyBox.Clear()
        $form.DialogResult = 'OK'
    })

    $form.Add_Shown({
        Update-View
        $form.Activate()
        if ($nameBox.Text) { $keyBox.Focus() } else { $nameBox.Focus() }
        if ($OnShown) { & $OnShown }
    })

    Set-WindowLook $form $theme.dark
    if ($form.ShowDialog() -eq 'OK') { $form.Tag } else { 'CANCELLED' }
    $form.Dispose()
}

# Dot-sourcing loads the functions without opening the window (used for testing).
if ($MyInvocation.InvocationName -eq '.') { return }

if ($Check) {
    foreach ($key in ($Check -split ',')) {
        $found = @('vault', 'envfile', 'user' | Where-Object { Test-KeyExists $ProjectDir $key $_ })
        "${key}: $(if ($found) { $found -join ',' } else { 'missing' })"
    }
    return
}

if ($Manual) { Invoke-Manual; return }

try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Add-Type -Namespace AddKey -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(System.IntPtr window, uint affinity);
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr window, int attribute, ref int value, int size);
'@
    $null = [AddKey.Native]::SetProcessDPIAware()  # keeps text sharp on scaled screens
    [Windows.Forms.Application]::EnableVisualStyles()
    Show-KeyForm
} catch {
    "ERROR: the window failed: $($_.Exception.GetBaseException().Message)"
    $quoted = $Name, $ProjectDir | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }
    "MANUAL: run in your own terminal: & '$($PSCommandPath.Replace("'", "''"))' -Manual -Name $($quoted[0]) -Target $Target -ProjectDir $($quoted[1])"
}
