# SimpleTV

A simple IPTV player for Android (phones and TV boxes), Windows, Mac and Linux.
Paste your provider's link, give them your device ID, and watch. Live TV, Movies, TV Shows, Downloads, and automatic updates.

---

## One-time setup (about 10 minutes, all free)

### 1. Make a GitHub account
Go to https://github.com and sign up (free).

### 2. Create a new repository
- Click **+** (top right) → **New repository**
- Name: `simpletv`
- Choose **Public** (needed so the app can download its updates)
- Click **Create repository**

### 3. Upload these files
- On the new repo page, click **uploading an existing file**
- Unzip `SimpleTV-source.zip` on your computer, open the folder, select **everything inside it** (including the `.github` folder) and drag it into the page
  - On a Mac, press Cmd+Shift+. in Finder to see the `.github` folder. On Windows, turn on "Hidden items" in File Explorer's View menu.
- Click **Commit changes**

### 4. Add your signing key (keeps updates working on Android)
- In your repo: **Settings** → **Secrets and variables** → **Actions** → **New repository secret**
- Add the two secrets from `SECRETS-keep-private.txt` (name and value, exactly as written)
- Never upload that file or the `.jks` file to GitHub. Keep them backed up somewhere safe.

### 5. Build it
- Go to the **Actions** tab → **Build SimpleTV** → **Run workflow**
- Wait about 15–20 minutes. When it's done, open **Releases** on the right side of your repo's main page.

## Installing

| Device | File | How |
|---|---|---|
| Android phone / TV box | `SimpleTV-android.apk` | Download, open it, allow "Install unknown apps" if asked, tap Install. On a TV box, use the free "Downloader" app with the APK link. |
| Windows | `SimpleTV-windows.zip` | Unzip, run `simple_tv.exe`. If SmartScreen warns, click More info → Run anyway. |
| Mac | `SimpleTV-macos.zip` | Unzip, right-click `simple_tv.app` → Open → Open (needed once because it isn't from the App Store). |
| iPhone / iPad | `SimpleTV-iphone-ipad.ipa` | No App Store needed. On a computer, install the free **Sideloadly** (sideloadly.io), plug in the iPhone/iPad, drag the `.ipa` in, sign in with your Apple ID, press Start. On the iPhone: Settings → General → VPN & Device Management → trust your Apple ID; on iOS 16+ also turn on Settings → Privacy & Security → Developer Mode. With a free Apple ID it must be re-installed every 7 days (Sideloadly can do it over Wi-Fi), or use AltStore, which refreshes it for you. |
| Linux | `SimpleTV-linux-x86_64.AppImage` | One file, nothing to install. The first time: right-click → Properties → Permissions → tick "Allow executing file as program" (or run `chmod +x SimpleTV-linux-x86_64.AppImage`). Then double-click it. |

## Updates
Every time the code on GitHub changes, a new Release is built automatically (all versions, including the web one).
Every app checks for it when it opens, and from **Settings → Check for updates**, then offers to install it.

### Updating through your home network
Pick one computer that's usually on (a desktop PC is ideal):
1. Run the web version on it: `python3 simpletv_web.py` (get it from your Releases).
2. Settings → Home network → turn on **Share updates with my home**, type your repository name (like `yourname/simpletv`) and Save.
3. Leave it running. It downloads each new version from GitHub once (and checks every 6 hours).

Phones, TV boxes and other computers on the same Wi-Fi find it on their own and update from it.
If a device doesn't find it, type the address shown on that computer (like `192.168.1.20:8766`) in the app's
Settings → Home update computer.

## Notes
- Downloads run while the app is open. Some providers stream movies in a format (HLS) that can't be saved; the app will say so.
- Plain M3U playlist links also work, as a fallback.
