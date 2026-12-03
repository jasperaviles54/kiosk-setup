# =====================================================================
#  Company Phone Manager  -  single-tool GUI for managing the kiosk phone.
#  Crisp text (DPI-aware), live status + phone info, app picker for Extract.
# =====================================================================

# --- DPI awareness FIRST (before any window) so text isn't blurry on scaled displays ---
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class NativeDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }
"@
try { [NativeDpi]::SetProcessDPIAware() | Out-Null } catch {}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
[System.Windows.Forms.Application]::EnableVisualStyles()

# DPI scale factor (1.0 at 96 dpi, 1.5 at 150%, etc.)
$g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$script:scale = $g.DpiX / 96.0
$g.Dispose()
function S([double]$n) { [int][math]::Round($n * $script:scale) }

$root = $PSScriptRoot
if (-not $root) { $root = Split-Path -Parent $MyInvocation.MyCommand.Path }

function Find-Adb {
  $local = Join-Path $root "platform-tools\adb.exe"
  if (Test-Path $local) { return $local }
  $cmd = Get-Command adb -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return $null
}

# palette
$cBg     = [System.Drawing.Color]::FromArgb(15,27,61)
$cPanel  = [System.Drawing.Color]::FromArgb(28,40,80)
$cText   = [System.Drawing.Color]::White
$cGreen  = [System.Drawing.Color]::FromArgb(46,160,67)
$cBlue   = [System.Drawing.Color]::FromArgb(40,110,210)
$cGrey   = [System.Drawing.Color]::FromArgb(70,84,124)

# ---------- background work (separate job, keeps UI responsive) ----------
$ProvisionWork = {
  param($adb, $root, $serial, $selectionJson, $installWorkText)
  function ok($m) { Write-Output ([string]$m) }
  $state = (& $adb -s $serial get-state 2>&1 | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $state -ne 'device') {
    ok "STOPPED - the selected phone is no longer authorized/connected. Reconnect it and retry."
    return
  }
  $kiosk = Join-Path $root "kioskapp\build\kiosk-signed.apk"
  if (-not (Test-Path $kiosk)) { ok "ERROR: kiosk app not found at $kiosk"; return }
  $owner = (& $adb -s $serial shell dpm list-owners 2>&1 | Out-String)
  if ($LASTEXITCODE -ne 0) { ok "STOPPED - could not read device ownership: $owner"; return }
  $managed = $owner -match 'com\.laguardia\.kiosk'
  if (-not $managed -and $owner -notmatch 'no owners') {
    ok "STOPPED - phone has a different owner or its ownership could not be determined."
    return
  }
  if (-not $managed) {
    $accountOutput = (& $adb -s $serial shell dumpsys account 2>&1 | Out-String)
    $accountCounts = @([regex]::Matches($accountOutput, 'Accounts:\s*(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    if ($LASTEXITCODE -ne 0 -or $accountCounts.Count -eq 0 -or @($accountCounts | Where-Object { $_ -gt 0 }).Count -gt 0) {
      ok "STOPPED - fresh kiosk setup requires no configured accounts. Remove accounts, then retry."
      return
    }
  }
  if ($managed) { ok "Existing kiosk -> update kiosk and install only selected apps." }
  else { ok "Unmanaged phone -> set up kiosk and install only selected apps." }
  & $adb -s $serial shell settings put global verifier_verify_adb_installs 0 *> $null
  if (-not $managed) { & $adb -s $serial shell settings put global package_verifier_enable 0 *> $null }
  ok "Installing latest kiosk app..."
  $result = @(& $adb -s $serial install -r $kiosk 2>&1)
  $installExitCode = $LASTEXITCODE
  foreach ($line in $result) { ok $line }
  if ($installExitCode -ne 0 -or -not ($result -match '^\s*Success\s*$')) {
    ok "STOPPED - kiosk installation failed. Selected apps were not installed."
    return
  }
  if (-not $managed) {
    ok "Setting device owner..."
    $result = @(& $adb -s $serial shell dpm set-device-owner com.laguardia.kiosk/.AdminReceiver 2>&1)
    $ownerExitCode = $LASTEXITCODE
    foreach ($line in $result) { ok $line }
    if ($ownerExitCode -ne 0 -or -not ($result -match '^\s*Success')) {
      ok "STOPPED - could not set device owner. Selected apps were not installed."
      return
    }
  }
  $installer = [scriptblock]::Create($installWorkText)
  & $installer $adb $serial $selectionJson
  $result = @(& $adb -s $serial shell am start -n com.laguardia.kiosk/.KioskActivity 2>&1)
  if ($LASTEXITCODE -ne 0) { ok "WARNING - could not open the kiosk: $result"; return }
  ok "DONE - kiosk ready. Review selected-app results above for any installation failures."
}
$ExtractWork = {
  param($adb, $root, $pkg)
  function ok($m) { Write-Output ([string]$m) }
  $paths = (& $adb shell pm path $pkg) -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -like "package:*" } | ForEach-Object { $_.Substring(8).Trim() }
  if (-not $paths) { ok "Not installed on this phone: $pkg"; return }
  $dest = Join-Path $root "apks\$pkg"
  if (Test-Path $dest) { Get-ChildItem $dest -File | Remove-Item -Force -ErrorAction SilentlyContinue }
  New-Item -ItemType Directory $dest -Force | Out-Null
  ok "Extracting $pkg ($($paths.Count) part(s)) - this can take a minute..."
  foreach ($p in $paths) { ok "  pulling $p"; & $adb pull $p $dest *> $null }
  ok "DONE - saved into apks\$pkg"
}
$InstallWork = {
  param($adb, $serial, $selectionJson)
  function ok($m) { Write-Output ([string]$m) }
  $state = (& $adb -s $serial get-state 2>&1 | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $state -ne 'device') {
    ok "STOPPED - the selected phone is no longer authorized/connected. Reconnect it and retry."
    return
  }
  $selectedPaths = ConvertFrom-Json -InputObject $selectionJson
  $selectedPaths = @($selectedPaths)
  if ($selectedPaths.Count -eq 0) { ok "No apps selected."; return }
  $succeeded = 0
  $failed = 0
  ok "Installing selected apps on $serial. Existing app data is kept."
  foreach ($selectedPath in $selectedPaths) {
    try {
      $item = Get-Item -LiteralPath $selectedPath -ErrorAction Stop
      if ($item.PSIsContainer) {
        $parts = @(Get-ChildItem -LiteralPath $item.FullName -Filter *.apk -File -ErrorAction Stop | Sort-Object Name | ForEach-Object { $_.FullName })
      } elseif ($item.Extension -eq '.apk') {
        $parts = @($item.FullName)
      } else {
        throw "Selected file is not an APK."
      }
      if ($parts.Count -eq 0) { throw "No APK files found in the selected folder." }
      ok ("Installing " + $item.Name + " (" + $parts.Count + " part(s))...")
      if ($parts.Count -eq 1) {
        $result = @(& $adb -s $serial install -r $parts[0] 2>&1)
      } else {
        $result = @(& $adb -s $serial install-multiple -r @parts 2>&1)
      }
      $installExitCode = $LASTEXITCODE
      foreach ($line in $result) { ok $line }
      if ($installExitCode -ne 0 -or -not ($result -match '^\s*Success\s*$')) {
        throw "ADB did not report a successful installation (exit $installExitCode)."
      }
      $succeeded++
    } catch {
      $failed++
      ok ("FAILED: " + $selectedPath + " - " + $_.Exception.Message)
    }
  }
  ok "RESULT - $succeeded installed, $failed failed."
  if ($succeeded -gt 0) { ok "To show new apps in the kiosk: Admin Settings > App Management > select apps > Save & Apply." }
}

function Get-ExtractedApps {
  $apksDir = Join-Path $root 'apks'
  foreach ($item in (Get-ChildItem -LiteralPath $apksDir -ErrorAction SilentlyContinue | Sort-Object Name)) {
    if ($item.PSIsContainer) {
      $parts = @(Get-ChildItem -LiteralPath $item.FullName -Filter *.apk -File)
    } elseif ($item.Extension -eq '.apk') {
      $parts = @($item)
    } else { continue }
    if ($parts.Count -eq 0) { continue }
    $label = switch ($item.Name) {
      'com.facebook.orca' { 'Messenger (com.facebook.orca)' }
      'com.viber.voip' { 'Viber (com.viber.voip)' }
      default { $item.Name }
    }
    $packageName = $null
    if ($item.PSIsContainer -and $item.Name -match '^[a-zA-Z][\w]*(\.[a-zA-Z][\w]*)+$') { $packageName = $item.Name }
    [pscustomobject]@{ DisplayName = "$label - $($parts.Count) APK(s)"; Path = $item.FullName; PackageName = $packageName }
  }
}

function Get-AppInstallChoices($adb, $serial) {
  $packages = @(& $adb -s $serial shell pm list packages 2>&1)
  if ($LASTEXITCODE -ne 0 -or ($packages -match '^\s*(Error|Failure|Exception)')) { throw "Could not check installed apps: $packages" }
  $installed = @($packages | ForEach-Object { if ("$_" -match '^package:(\S+)\s*$') { $matches[1] } })
  if ($installed.Count -eq 0) { throw 'No installed packages were returned. Reconnect the phone and retry.' }
  foreach ($app in (Get-ExtractedApps)) {
    $missing = $false
    if (-not $app.PackageName) { $status = 'Status unknown' }
    elseif ($installed -contains $app.PackageName) { $status = 'Installed' }
    else { $status = 'Missing'; $missing = $true }
    [pscustomobject]@{ DisplayName = "[$status] $($app.DisplayName)"; Path = $app.Path; Selected = $missing }
  }
}

function Get-InstallTarget($adb) {
  $deviceOutput = @(& $adb devices 2>&1)
  if ($LASTEXITCODE -ne 0) { Write-Log "Could not list phones: $deviceOutput"; return $null }
  $devices = @($deviceOutput | ForEach-Object {
    if ("$_" -match '^(\S+)\t(\S+)') {
      [pscustomobject]@{ Serial = $matches[1]; State = $matches[2] }
    }
  })
  if ($devices.Count -ne 1) { Write-Log "Connect exactly one phone before setup/update."; return $null }
  if ($devices[0].State -ne 'device') { Write-Log "Unlock the phone and authorize USB debugging, then retry."; return $null }
  return $devices[0].Serial
}

# ---------- window ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = "Company Phone Manager"
$form.ClientSize = New-Object System.Drawing.Size((S 560),(S 530))
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedSingle"
$form.MaximizeBox = $false
$form.BackColor = $cBg
$form.Font = New-Object System.Drawing.Font("Segoe UI",10)

function Add-Label($text,$x,$y,$w,$h,$size,$bold,$fore) {
  $l = New-Object System.Windows.Forms.Label
  $l.Text = $text
  $l.Location = New-Object System.Drawing.Point((S $x),(S $y))
  $l.Size = New-Object System.Drawing.Size((S $w),(S $h))
  $st = if ($bold) { [System.Drawing.FontStyle]::Bold } else { [System.Drawing.FontStyle]::Regular }
  $l.Font = New-Object System.Drawing.Font("Segoe UI",$size,$st)
  $l.ForeColor = $fore
  $form.Controls.Add($l)
  return $l
}

Add-Label "Kiosk Manager" 20 12 300 34 16 $true $cText | Out-Null

$statusBox = Add-Label "" 20 54 520 32 11 $true $cText
$statusBox.BackColor = $cPanel
$statusBox.TextAlign = "MiddleLeft"

Add-Label "This phone" 20 96 200 20 9 $true ([System.Drawing.Color]::Silver) | Out-Null
$info = New-Object System.Windows.Forms.TextBox
$info.Multiline = $true; $info.ReadOnly = $true; $info.BorderStyle = "None"
$info.Location = New-Object System.Drawing.Point((S 20),(S 118))
$info.Size = New-Object System.Drawing.Size((S 520),(S 86))
$info.BackColor = $cPanel; $info.ForeColor = $cText
$info.Font = New-Object System.Drawing.Font("Consolas",9)
$form.Controls.Add($info)

function New-KButton($text,$x,$y,$w,$back,$fore) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = $text
  $b.Location = New-Object System.Drawing.Point((S $x),(S $y))
  $b.Size = New-Object System.Drawing.Size((S $w),(S 44))
  $b.Font = New-Object System.Drawing.Font("Segoe UI",10,[System.Drawing.FontStyle]::Bold)
  $b.BackColor = $back; $b.ForeColor = $fore
  $b.FlatStyle = "Flat"; $b.FlatAppearance.BorderSize = 0
  $form.Controls.Add($b)
  return $b
}
$btnSetup      = New-KButton "Set up / Update phone" 20  220 255 $cGreen $cText
$btnExtract    = New-KButton "Extract app..."         285 220 255 $cBlue  $cText
$btnRefresh    = New-KButton "Refresh"                20  272 255 $cGrey  $cText
$btnDisconnect = New-KButton "Disconnect (safe)"      285 272 255 $cGrey  $cText

$log = New-Object System.Windows.Forms.TextBox
$log.Multiline = $true; $log.ScrollBars = "Vertical"; $log.ReadOnly = $true
$log.Location = New-Object System.Drawing.Point((S 20),(S 332))
$log.Size = New-Object System.Drawing.Size((S 520),(S 185))
$log.BackColor = [System.Drawing.Color]::Black
$log.ForeColor = [System.Drawing.Color]::LightGreen
$log.Font = New-Object System.Drawing.Font("Consolas",9)
$form.Controls.Add($log)

function Write-Log($m) { $log.AppendText((Get-Date -Format "HH:mm:ss") + "  " + $m + "`r`n") }

$script:prevConnected = $false

function Update-Info {
  try {
    $adb = Find-Adb
    if (-not $adb) { $info.Text = "  ADB not found - install Platform Tools"; return }
    $devs = (& $adb devices 2>$null | Out-String)
    if ($devs -notmatch "(?m)\tdevice\s*$") { $info.Text = "  (no phone connected)"; return }
    $model = (& $adb shell getprop ro.product.model 2>$null | Out-String).Trim()
    $ver   = (& $adb shell getprop ro.build.version.release 2>$null | Out-String).Trim()
    $owner = (& $adb shell dpm list-owners 2>$null | Out-String)
    if ($owner -match "laguardia\.kiosk") { $kioskTxt = "YES (device owner / locked)" }
    elseif ($owner -match "no owners")    { $kioskTxt = "no - fresh / unmanaged" }
    else                                   { $kioskTxt = "managed by another owner" }
    $appVer = ""
    if ($owner -match "laguardia\.kiosk") {
      $versionMatches = @(& $adb shell dumpsys package com.laguardia.kiosk 2>$null | Select-String "versionName" | Select-Object -First 1)
      if ($versionMatches.Count -gt 0) {
        $versionLine = [string]$versionMatches[0].Line
        $appVer = ($versionLine -replace ".*versionName=","").Trim()
      }
    }
    $accountMatches = @(& $adb shell dumpsys account 2>$null | Select-String "Accounts:\s*\d" | Select-Object -First 1)
    $acc = "unknown"
    if ($accountMatches.Count -gt 0) {
      $accountLine = [string]$accountMatches[0].Line
      $acc = ($accountLine -replace ".*Accounts:\s*","").Trim()
    }
    $lines = @()
    $lines += ("Model:    " + $model + "    Android " + $ver)
    $lines += ("Kiosk:    " + $kioskTxt + $(if ($appVer) { "   (app v" + $appVer + ")" } else { "" }))
    $lines += ("Google account(s) on device: " + $acc)
    $info.Text = ($lines -join "`r`n")
  } catch {
    Write-Log ("Phone info check failed: " + $_.Exception.Message)
    $info.Text = "  (could not read phone info; see log)"
  }
}

function Update-Status {
  try {
    $adb = Find-Adb
    if (-not $adb) {
      $statusBox.Text = "  ADB unavailable -- install Platform Tools"
      $statusBox.ForeColor = [System.Drawing.Color]::Gold
      $info.Text = "  Put adb.exe in platform-tools or add it to PATH."
      $script:prevConnected = $false
      return
    }
    $devs = (& $adb devices 2>$null | Out-String)
    $connected = $false
    if ($devs -match "unauthorized") {
      $statusBox.Text = "  Phone: UNAUTHORIZED  --  unlock it + tap 'Allow'"; $statusBox.ForeColor = [System.Drawing.Color]::Gold
    } elseif ($devs -match "(?m)\tdevice\s*$") {
      $connected = $true
      $owner = (& $adb shell dpm list-owners 2>$null | Out-String)
      if ($owner -match "laguardia\.kiosk") { $statusBox.Text = "  Phone: CONNECTED  --  kiosk (managed/locked)"; $statusBox.ForeColor = [System.Drawing.Color]::LightGreen }
      elseif ($owner -match "no owners")    { $statusBox.Text = "  Phone: CONNECTED  --  fresh, ready to set up"; $statusBox.ForeColor = [System.Drawing.Color]::DeepSkyBlue }
      else                                   { $statusBox.Text = "  Phone: CONNECTED  --  managed by another owner"; $statusBox.ForeColor = [System.Drawing.Color]::Gold }
    } else {
      $statusBox.Text = "  Phone: not connected"; $statusBox.ForeColor = [System.Drawing.Color]::Silver
    }
    if ($connected -and -not $script:prevConnected) { Update-Info }
    elseif (-not $connected) { $info.Text = "  (no phone connected)" }
    $script:prevConnected = $connected
  } catch {
    Write-Log ("Status check failed: " + $_.Exception.Message)
    $statusBox.Text = "  Status check error -- see log"
    $statusBox.ForeColor = [System.Drawing.Color]::Silver
  }
}

function Set-Busy($on) {
  $btnSetup.Enabled = -not $on; $btnExtract.Enabled = -not $on; $btnDisconnect.Enabled = -not $on
  if ($on) { $statusBox.Text = "  Working...  (watch the log below)"; $statusBox.ForeColor = [System.Drawing.Color]::Gold }
}

$script:job = $null
$statusTimer = New-Object System.Windows.Forms.Timer
$statusTimer.Interval = 3000
$statusTimer.Add_Tick({ Update-Status })

$pollTimer = New-Object System.Windows.Forms.Timer
$pollTimer.Interval = 700
$pollTimer.Add_Tick({
  if ($script:job) {
    $out = Receive-Job $script:job 2>&1
    foreach ($line in $out) { if ($line -ne $null -and ("$line").Trim() -ne "") { Write-Log ("$line") } }
    if ($script:job.State -ne 'Running') {
      $pollTimer.Stop(); Remove-Job $script:job -Force -ErrorAction SilentlyContinue; $script:job = $null
      Set-Busy $false; $statusTimer.Start(); Update-Status; Update-Info
    }
  }
})

function Start-Work($block, $argList) {
  if ($script:job) { Write-Log "A task is already running - please wait."; return }
  Set-Busy $true; $statusTimer.Stop()
  $script:job = Start-Job -ScriptBlock $block -ArgumentList $argList
  $pollTimer.Start()
}

function Show-PackagePicker {
  $adb = Find-Adb
  if (-not $adb) { [System.Windows.Forms.MessageBox]::Show("ADB not found. Install Android Platform Tools in the platform-tools folder or add adb to PATH.","Extract") | Out-Null; return $null }
  $devs = (& $adb devices 2>$null | Out-String)
  if ($devs -notmatch "(?m)\tdevice\s*$") { [System.Windows.Forms.MessageBox]::Show("Connect an authorized phone first.","Extract") | Out-Null; return $null }
  $pkgs = & $adb shell pm list packages -3 2>$null | ForEach-Object { ($_ -replace "package:","").Trim() } | Where-Object { $_ } | Sort-Object
  $pf = New-Object System.Windows.Forms.Form
  $pf.Text = "Pick an app to extract"; $pf.ClientSize = New-Object System.Drawing.Size((S 380),(S 360))
  $pf.StartPosition = "CenterParent"; $pf.FormBorderStyle = "FixedDialog"; $pf.MaximizeBox = $false; $pf.MinimizeBox = $false
  $pf.Font = New-Object System.Drawing.Font("Segoe UI",10)
  $lb = New-Object System.Windows.Forms.ListBox
  $lb.Location = New-Object System.Drawing.Point((S 12),(S 12)); $lb.Size = New-Object System.Drawing.Size((S 356),(S 286))
  $lb.Font = New-Object System.Drawing.Font("Consolas",9)
  foreach ($p in $pkgs) { [void]$lb.Items.Add($p) }
  $vi = $lb.Items.IndexOf("com.viber.voip"); if ($vi -ge 0) { $lb.SelectedIndex = $vi } elseif ($lb.Items.Count -gt 0) { $lb.SelectedIndex = 0 }
  $ok = New-Object System.Windows.Forms.Button; $ok.Text = "Extract"; $ok.Location = New-Object System.Drawing.Point((S 196),(S 312)); $ok.Size = New-Object System.Drawing.Size((S 84),(S 32)); $ok.DialogResult = "OK"
  $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = "Cancel"; $cancel.Location = New-Object System.Drawing.Point((S 286),(S 312)); $cancel.Size = New-Object System.Drawing.Size((S 84),(S 32)); $cancel.DialogResult = "Cancel"
  $pf.Controls.Add($lb); $pf.Controls.Add($ok); $pf.Controls.Add($cancel)
  $pf.AcceptButton = $ok; $pf.CancelButton = $cancel
  $res = $pf.ShowDialog($form)
  if ($res -eq "OK" -and $lb.SelectedItem) { return [string]$lb.SelectedItem } else { return $null }
}

function Show-ExtractedAppPicker($apps) {
  $picker = New-Object System.Windows.Forms.Form
  $picker.Text = 'Set up / Update phone - choose apps'
  $picker.ClientSize = New-Object System.Drawing.Size((S 520),(S 410))
  $picker.StartPosition = 'CenterParent'; $picker.FormBorderStyle = 'FixedDialog'
  $picker.MaximizeBox = $false; $picker.MinimizeBox = $false
  $picker.Font = New-Object System.Drawing.Font('Segoe UI',10)
  $hint = New-Object System.Windows.Forms.Label
  $hint.Text = "Kiosk will be installed/updated. Missing apps are preselected; installed apps are left unticked. Tick an installed app only to reinstall/update it. Existing app data is kept."
  if (@($apps).Count -eq 0) { $hint.Text = "No extracted apps found. Continue to install/update only the kiosk, or cancel and use 'Extract app...' first." }
  $hint.Location = New-Object System.Drawing.Point((S 12),(S 12))
  $hint.Size = New-Object System.Drawing.Size((S 496),(S 76))
  $list = New-Object System.Windows.Forms.CheckedListBox
  $list.Location = New-Object System.Drawing.Point((S 12),(S 94))
  $list.Size = New-Object System.Drawing.Size((S 496),(S 244))
  $list.CheckOnClick = $true; $list.HorizontalScrollbar = $true
  $list.DisplayMember = 'DisplayName'
  foreach ($app in $apps) { [void]$list.Items.Add($app, [bool]$app.Selected) }
  $install = New-Object System.Windows.Forms.Button
  $install.Text = 'Continue'
  $install.Location = New-Object System.Drawing.Point((S 252),(S 360))
  $install.Size = New-Object System.Drawing.Size((S 144),(S 36))
  $install.DialogResult = 'OK'
  $cancel = New-Object System.Windows.Forms.Button
  $cancel.Text = 'Cancel'; $cancel.DialogResult = 'Cancel'
  $cancel.Location = New-Object System.Drawing.Point((S 404),(S 360))
  $cancel.Size = New-Object System.Drawing.Size((S 104),(S 36))
  $picker.Controls.AddRange(@($hint, $list, $install, $cancel))
  $picker.AcceptButton = $install; $picker.CancelButton = $cancel
  try {
    if ($picker.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
      return [pscustomobject]@{ Paths = @($list.CheckedItems | ForEach-Object { $_.Path }) }
    }
  } finally { $picker.Dispose() }
}

$btnSetup.Add_Click({
  $adbPath = Find-Adb
  if (-not $adbPath) { Write-Log "ADB not found. Install Platform Tools in platform-tools or add adb to PATH."; Update-Status; return }
  $serial = Get-InstallTarget $adbPath
  if (-not $serial) { return }
  try {
    $choices = @(Get-AppInstallChoices $adbPath $serial)
    $selection = Show-ExtractedAppPicker $choices
    if ($null -eq $selection) { return }
    $selectionJson = ConvertTo-Json -InputObject @($selection.Paths) -Compress
    Write-Log "=== Set up / Update phone on $serial ==="
    Start-Work $ProvisionWork @($adbPath, $root, $serial, $selectionJson, $InstallWork.ToString())
  } catch { Write-Log ("Could not start setup: " + $_.Exception.Message) }
})
$btnExtract.Add_Click({
  $pkg = Show-PackagePicker
  if ($pkg) {
    $adbPath = Find-Adb
    if (-not $adbPath) { Write-Log "ADB not found. Install Platform Tools in platform-tools or add adb to PATH."; Update-Status; return }
    Write-Log "=== Extract $pkg ==="
    Start-Work $ExtractWork @($adbPath,$root,$pkg)
  }
})
$btnRefresh.Add_Click({ Update-Status; Update-Info; Write-Log "Status refreshed." })
$btnDisconnect.Add_Click({
  $adbPath = Find-Adb
  if ($adbPath) { try { & $adbPath kill-server 2>$null } catch {} }
  Write-Log "ADB stopped - safe to unplug."
  $statusBox.Text = "  Phone: disconnected (ADB stopped)"
  $statusBox.ForeColor = [System.Drawing.Color]::Silver
  $info.Text = "  (no phone connected)"
  $script:prevConnected = $false
})

$form.Add_FormClosing({ if ($script:job) { Stop-Job $script:job -ErrorAction SilentlyContinue; Remove-Job $script:job -Force -ErrorAction SilentlyContinue } })

Write-Log "Kiosk Manager ready."
Update-Status
$statusTimer.Start()
[void]$form.ShowDialog()
