# Company Phone Kiosk Setup Kit

Turns an Android phone into a **locked company phone**. It only shows the apps you allow — by default, Viber. A custom **device-owner** app uses Android **lock task** mode. 100% free, no cloud, no subscription, no third-party dependence.

---

## Features

- 🔒 **Lock Task Mode** — Android device-owner lockdown; employees can't exit, install apps, or access settings
- 🖥️ **One-Click Setup** — double-click `KioskManager.bat` to provision a phone from a PC
- 📱 **On-Phone Admin** — manage apps, PINs, Google accounts, and maintenance mode directly on the phone (no PC needed)
- 🔄 **Key Rotation** — two PINs: servicing (`246810`) for quick Wi-Fi fixes, master (`911911`) for full admin access
- 📦 **App Extraction** — pull Viber from the phone and install it during provisioning
- **Combined Setup and App Selection** — setup/update detects installed apps and lets you choose extracted apps, including on phones already managed by the kiosk
- 👤 **Single Google Account Lock** — optionally restrict the phone to one employee Gmail account
- 🛠️ **Maintenance Mode** — pause the kiosk to clear app data, remove apps, or reconfigure
- ⬆️ **Update Detection** — Kiosk Manager auto-detects existing installations and updates without wiping

---

## Demo

https://github.com/user-attachments/assets/2fe8938e-52f6-4902-ac20-11953146a55a

---

## Tech Stack

| Layer | Technology |
|---|---|
| **Android App** | Java (compiled with Android SDK build-tools 35) |
| **Lock Mechanism** | Android DevicePolicyManager + Lock Task Mode |
| **PC Management** | PowerShell (KioskManager.ps1) |
| **USB Communication** | ADB (Android Debug Bridge) |
| **APK Signing** | Self-signed keystore (`kiosk.jks`) |
| **Target Device** | Android phone (Android 9 or newer) |

---

## Architecture

```
PC (Windows)                          Phone (Android)
  │                                     │
  ├── KioskManager.bat                  ├── Kiosk App (device-owner)
  │     └── KioskManager.ps1           │     ├── Lock Task Mode
  │           ├── Set up / Update       │     ├── App whitelist
  │           ├── Extract app           │     ├── PIN-protected admin panel
  │           └── Disconnect            │     ├── Google account lock
  │                                     │     └── Maintenance mode
  └── ADB (USB) ──────────────────────►│
        ├── Install kiosk APK          └── Whitelisted apps (configurable)
        ├── Set device-owner
        ├── Sideload apps
        └── Disable Play Protect
```

---

## Project Structure

```
kiosk-setup/
├── KioskManager.bat        # Entry point — double-click to launch
├── KioskManager.ps1        # PC-side management app (setup, extract, disconnect)
├── build-app.ps1           # Rebuild the kiosk APK after editing source (dev only)
├── README.md               # This file
├── kioskapp/
│   ├── AndroidManifest.xml # App permissions and device-admin declarations
│   ├── src/                # Java source code (KioskActivity, AdminReceiver, etc.)
│   ├── res/                # Android resources (layouts, drawables, strings)
│   └── build/
│       ├── kiosk-signed.apk  # Pre-built signed APK (ready to deploy)
│       └── kiosk.jks         # Signing keystore
├── apks/                   # Extracted app installers (populated via Extract app)
│   └── com.example.app/    # Split-APKs per app (one folder each)
├── platform-tools/         # adb.exe (Android Debug Bridge)
└── backup-scripts/         # Legacy standalone scripts (superseded by KioskManager)
```

---

## Setup Guide

### Prerequisites
- Windows PC with PowerShell
- USB data cable
- Android phone — no device owner or Google account signed in when you provision it
- [Android Platform Tools](https://developer.android.com/tools/releases/platform-tools) — download and extract into the `platform-tools/` folder (provides `adb.exe`)

### Set Up the Company Phone

The repository does not include Viber. Extract it from the A100CS first so the PC manager can install it during provisioning:

1. On the phone, finish Android setup and temporarily sign in to Google Play. Install Viber.
2. On the PC, connect the phone with a USB data cable, enable Developer options (tap **Build number** 7×) and turn on **USB debugging**. Accept the debugging prompt.
3. Open `KioskManager.bat`, click **Extract app...**, select `com.viber.voip`, and wait for the extract to finish. Confirm files exist under `apks\com.viber.voip`.
4. On the phone, remove the Google account from **Settings → Passwords & accounts**. Do not factory reset after extracting. The manager requires zero Google accounts when assigning device owner.
5. Back up anything needed. Then connect/authorize exactly one phone and click **Set up / Update phone**. Review the app checklist: missing apps are preselected, while installed apps are unticked. Select Viber if needed, then click **Continue**.
6. Wait for **DONE** and review the app installation results in the log. Setup installs the selected apps and locks the phone to the kiosk.

> If you prefer to begin from a factory reset, complete Android setup, temporarily add Google Play, install Viber, then remove the Google account before provisioning. `apks/` ships empty, so Viber must be extracted first. To unplug safely, click **Disconnect (safe)**.

---

## On-Phone Administration

No computer needed for day-to-day management. Tap the **"Company Phone" title 7 times** on the kiosk home screen:

| PIN | Access Level | What You Can Do |
|---|---|---|
| `246810` | Servicing | Opens Android Settings briefly (e.g., Wi-Fi). Re-locks on reboot |
| `911911` | Master | Full Admin Settings panel (see below) |

### Admin Settings (Master PIN)

- **App Management** — tick/untick which apps show in the kiosk, then Save & Apply
- **Change PINs** — update both servicing and master PINs
- **Open Android Settings** — access full device settings
- **Employee Google Account** — Unlock / Add / Lock (single Gmail only)
- **Maintenance Mode** — pause the kiosk to clear app data, manage apps, or uninstall. Tap **Re-lock kiosk** (or reboot) when done
- **Remove Management** — fully unlock the device for reconfiguring or retiring

> Change the default PINs after handover.

---

## Changing Allowed Apps

**Easiest:** on the phone via Admin Settings (master PIN → tick apps → Save).

**Set up/update a phone and install selected extracted apps:**

1. Reopen `KioskManager.bat` after updating the manager.
2. Connect exactly one phone, enable USB debugging, and authorize the PC.
3. Click **Set up / Update phone**. The checklist marks package folders **Installed** or **Missing**. Missing apps start checked; installed apps start unchecked. For Messenger only, tick **Messenger (com.facebook.orca)** and leave Viber unticked, then click **Continue**.
4. Check the log for the installation result. On the phone, open **Admin Settings → App Management**, enable the new app, then **Save & Apply**.

The picker lists package folders containing APKs and standalone APKs directly under `apks/`. Split APKs are installed together. Standalone APKs are marked **Status unknown** and start unchecked because their package cannot be identified from the filename. Only checked apps are installed or updated; existing data and logins on the destination phone are preserved. Installation errors (such as incompatible Android versions, older APK versions, or mismatched signatures) appear in the log without uninstalling the existing app.

**Set up / Update phone** updates the kiosk on an already managed phone and installs only checked apps. On an unmanaged phone, it also configures the kiosk as device owner (requiring no configured accounts). Existing Viber is left alone unless you explicitly tick it. You may untick all apps and continue with only the kiosk setup/update; **Cancel** stops before any installation. No separate install button is needed.

**Adding a new app:**
```
platform-tools\adb.exe install -r yourapp.apk
```
Then tick it in Admin Settings.

The fresh-install default app list is only Viber (`com.viber.voip`). It lives in `kioskapp/src/.../KioskActivity.java` (`DEFAULT_APPS`). Existing installations keep their saved app list; change it in Admin Settings and select only Viber.

---

## Employee Google Account

Lock the phone to a single employee Google account:

1. Admin panel → **Unlock Google accounts**
2. **Add / sign in a Google account** → sign in the employee's Gmail
3. **Lock to current Google account** → blocks adding any other account

**To change later:** Unlock → Open Android Settings → Passwords & accounts → remove old Gmail → Add new → Lock.

---

## Rebuilding the App

```powershell
# Requires Android SDK build-tools 35 + platform-35 and a JDK
.\build-app.ps1
```

Then deploy: connect the phone → **Company Phone Manager** → **Set up / Update phone** (detects existing kiosk and updates without wiping).

---

## Troubleshooting

| Problem | Solution |
|---|---|
| Phone stuck in kiosk | Master PIN → **Remove Management** → device unlocks, reconfigure |
| Phone completely unresponsive | Boot to **recovery** (Power + Volume Up) → **Wipe data/factory reset**, then re-provision |
| App needs re-registration | Master PIN → **Maintenance mode** → Settings → Apps → [App] → Storage → **Clear data** → **Re-lock kiosk** |

---

## Good to Know

- **PINs** are stored on the phone; defaults are `246810` (servicing) / `911911` (master)
- The app deliberately does **not** block USB installs, so it stays serviceable. Lock task still prevents employees from installing anything
- The kiosk APK is self-signed; first install needs Play Protect's ADB check off — Kiosk Manager handles this automatically
- Keep the phone on **Wi-Fi**; Viber can update via Play Store in the background (hidden from kiosk but still updates)
- Signing keystore: `kioskapp/build/kiosk.jks` (password `kioskpass`) — keep it, updates must use the same key
- Factory reset always works because no Google account = no reset lock

---

## Author

**Jasper T. Aviles** — Software Developer

- 🌐 [Portfolio](https://jasperaviles54.github.io/portfolio/)
- 💻 [GitHub](https://github.com/jasperaviles54)
