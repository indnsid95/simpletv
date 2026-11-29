"""Adjusts the platform folders that `flutter create` generates.

Run from the project root after `flutter create`:
    python tools/patch_platforms.py android|macos|linux|windows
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
        '    <uses-feature android:name="android.hardware.touchscreen" android:required="false"/>\n'
        '    <uses-feature android:name="android.software.leanback" android:required="false"/>\n'
    )
    if "android.permission.INTERNET" not in s:
        s = s.replace("<application", perms + "    <application", 1)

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


if __name__ == "__main__":
    target = sys.argv[1] if len(sys.argv) > 1 else ""
    if target == "android":
        patch_android()
    elif target == "macos":
        patch_macos()
    else:
        print("nothing to patch for", target)
