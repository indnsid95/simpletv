"""Adjusts the platform folders that `flutter create` generates.

Run from the project root after `flutter create`:
    python tools/patch_platforms.py android|ios|macos|linux|windows
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def patch_android():
    f = ROOT / "android/app/src/main/AndroidManifest.xml"
    s = f.read_text(encoding="utf-8")

    perms = (
        '    <uses-permission android:name="android.permission.INTERNET"/>\n'
        '    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>\n'
        '    <uses-permission android:name="android.permission.WAKE_LOCK"/>\n'
        '    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE"/>\n'
        '    <uses-permission android:name="android.permission.CHANGE_WIFI_MULTICAST_STATE"/>\n'
        '    <uses-feature android:name="android.hardware.touchscreen" android:required="false"/>\n'
        '    <uses-feature android:name="android.software.leanback" android:required="false"/>\n'
    )
    if "android.permission.INTERNET" not in s:
        s = s.replace("<application", perms + "    <application", 1)

    # Saving downloads in the phone's Download folder on Android 9 and 10.
    if "WRITE_EXTERNAL_STORAGE" not in s:
        s = s.replace(
            "<application",
            '<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="29"/>\n    <application',
            1,
        )
    if "requestLegacyExternalStorage" not in s:
        s = s.replace("<application", '<application\n        android:requestLegacyExternalStorage="true"', 1)

    # Back button: old-style handling, so Back goes to the previous screen
    # instead of closing the app (newer Android "predictive back" skips the app).
    s = re.sub(r'\s*android:enableOnBackInvokedCallback="[^"]*"', "", s)
    s = s.replace("<application", '<application\n        android:enableOnBackInvokedCallback="false"', 1)

    # App name, plain http links, Android TV banner.
    s = re.sub(r'android:label="[^"]*"', 'android:label="SimpleTV"', s, count=1)
    if "usesCleartextTraffic" not in s:
        s = s.replace(
            "<application",
            '<application\n        android:usesCleartextTraffic="true"\n        android:banner="@mipmap/ic_launcher"',
            1,
        )

    # Show the app on Android TV home screens.
    if "LEANBACK_LAUNCHER" not in s:
        s = s.replace(
            '<category android:name="android.intent.category.LAUNCHER"/>',
            '<category android:name="android.intent.category.LAUNCHER"/>\n'
            '                <category android:name="android.intent.category.LEANBACK_LAUNCHER"/>',
            1,
        )

    # Let url_launcher open the browser for updates.
    if 'android:scheme="https"' not in s:
        q = (
            "        <intent>\n"
            '            <action android:name="android.intent.action.VIEW"/>\n'
            '            <data android:scheme="https"/>\n'
            "        </intent>\n"
            "        <intent>\n"
            '            <action android:name="android.intent.action.VIEW"/>\n'
            '            <data android:scheme="http"/>\n'
            "        </intent>\n"
        )
        if "<queries>" in s:
            s = s.replace("<queries>", "<queries>\n" + q, 1)
        else:
            s = s.replace("</manifest>", "    <queries>\n" + q + "    </queries>\n</manifest>", 1)

    f.write_text(s, encoding="utf-8")
    print("Android manifest patched")


MAIN_ACTIVITY = """package %s

import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    private var lock: WifiManager.MulticastLock? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Keeps Wi-Fi listening for Chromecasts while SimpleTV is open
        // (Android drops those "who's there?" replies otherwise).
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            lock = wifi.createMulticastLock("simpletv-cast")
            lock?.setReferenceCounted(false)
            lock?.acquire()
        } catch (e: Exception) {
        }
        // Phones / tablets: use the screen's fastest refresh rate (90 / 120 Hz),
        // so 24, 30 and 60 fps video all move evenly (less judder).
        // TVs are left alone (switching there blanks the screen).
        try {
            if (Build.VERSION.SDK_INT >= 23) {
                val ui = getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
                if (ui.currentModeType != Configuration.UI_MODE_TYPE_TELEVISION) {
                    @Suppress("DEPRECATION")
                    val d = windowManager.defaultDisplay
                    val cur = d.mode
                    val best = d.supportedModes
                        .filter { it.physicalWidth == cur.physicalWidth && it.physicalHeight == cur.physicalHeight }
                        .maxByOrNull { it.refreshRate }
                    if (best != null && best.modeId != cur.modeId) {
                        val lp = window.attributes
                        lp.preferredDisplayModeId = best.modeId
                        window.attributes = lp
                    }
                }
            }
        } catch (e: Exception) {
        }
    }

    override fun onDestroy() {
        try {
            lock?.release()
        } catch (e: Exception) {
        }
        super.onDestroy()
    }
}
"""


def patch_android_activity():
    for f in (ROOT / "android/app/src/main").rglob("MainActivity.kt"):
        s = f.read_text(encoding="utf-8")
        if "MulticastLock" in s:
            return
        m = re.search(r"^package\s+([\w.]+)", s, flags=re.M)
        if not m:
            return
        f.write_text(MAIN_ACTIVITY % m.group(1), encoding="utf-8")
        print("Chromecast search enabled in", f)
        return


def patch_android_gradle():
    """Release builds run Android's optional "lint" checker, which can crash on
    plugins (not a problem in the app). Switch it off for release builds."""
    for name in ("android/app/build.gradle.kts", "android/app/build.gradle"):
        f = ROOT / name
        if not f.exists():
            continue
        s = f.read_text(encoding="utf-8")
        if "checkReleaseBuilds" in s:
            return
        kts = name.endswith(".kts")
        block = (
            "    lint {\n        checkReleaseBuilds = false\n        abortOnError = false\n    }\n"
            if kts else
            "    lintOptions {\n        checkReleaseBuilds false\n        abortOnError false\n    }\n"
        )
        m = re.search(r"^android\s*\{\s*\n", s, flags=re.M)
        if m:
            s = s[:m.end()] + block + s[m.end():]
            f.write_text(s, encoding="utf-8")
            print("lint check off for release builds in", name)
        return


def patch_macos():
    for name in ("DebugProfile.entitlements", "Release.entitlements"):
        f = ROOT / "macos/Runner" / name
        s = f.read_text(encoding="utf-8")
        if "com.apple.security.network.client" not in s:
            s = s.replace(
                "<dict>",
                "<dict>\n\t<key>com.apple.security.network.client</key>\n\t<true/>"
                "\n\t<key>com.apple.security.files.downloads.read-write</key>\n\t<true/>",
                1,
            )
            f.write_text(s, encoding="utf-8")
    print("macOS entitlements patched")


def _plist_add(path, entries):
    f = ROOT / path
    s = f.read_text(encoding="utf-8")
    add = "".join("\t<key>%s</key>\n\t%s\n" % (k, v) for k, v in entries if "<key>%s</key>" % k not in s)
    if add:
        i = s.rindex("</dict>")
        s = s[:i] + add + s[i:]
        f.write_text(s, encoding="utf-8")


def patch_ios():
    # Plain http links (most IPTV providers), the app name, and downloads
    # visible in the Files app.
    _plist_add("ios/Runner/Info.plist", [
        ("NSAppTransportSecurity", "<dict>\n\t\t<key>NSAllowsArbitraryLoads</key>\n\t\t<true/>\n\t</dict>"),
        ("CFBundleDisplayName", "<string>SimpleTV</string>"),
        ("UIFileSharingEnabled", "<true/>"),
        ("LSSupportsOpeningDocumentsInPlace", "<true/>"),
        ("NSLocalNetworkUsageDescription", "<string>SimpleTV looks for your home computer and your Chromecast.</string>"),
        ("NSBonjourServices", "<array>\n\t\t<string>_googlecast._tcp</string>\n\t</array>"),
    ])
    s = (ROOT / "ios/Runner/Info.plist").read_text(encoding="utf-8")
    s = re.sub(r"(<key>CFBundleDisplayName</key>\s*<string>)[^<]*(</string>)", r"\1SimpleTV\2", s)
    (ROOT / "ios/Runner/Info.plist").write_text(s, encoding="utf-8")
    pod = ROOT / "ios/Podfile"
    if pod.exists():
        t = pod.read_text(encoding="utf-8")
        t = re.sub(r"^#?\s*platform :ios, '[0-9.]+'", "platform :ios, '13.0'", t, flags=re.M)
        if "platform :ios" not in t:
            t = "platform :ios, '13.0'\n" + t
        pod.write_text(t, encoding="utf-8")
    print("iOS Info.plist patched")


if __name__ == "__main__":
    target = sys.argv[1] if len(sys.argv) > 1 else ""
    if target == "android":
        patch_android()
        patch_android_gradle()
        patch_android_activity()
    elif target == "macos":
        patch_macos()
        _plist_add("macos/Runner/Info.plist", [
            ("NSAppTransportSecurity", "<dict>\n\t\t<key>NSAllowsArbitraryLoads</key>\n\t\t<true/>\n\t</dict>"),
        ])
    elif target == "ios":
        patch_ios()
    else:
        print("nothing to patch for", target)
