"""Prepare release packages, update feeds, and package-manager manifests."""
import argparse
import hashlib
import json
import plistlib
import re
import shutil
import subprocess
import tempfile
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

parser = argparse.ArgumentParser()
parser.add_argument("tag")
parser.add_argument("notes", type=Path)
parser.add_argument("--app", type=Path)
parser.add_argument("--apk", type=Path)
parser.add_argument("--windows-zip", type=Path, help="Velopack WinDeck-win-Portable.zip")
parser.add_argument("--identity", help="Mac codesign identity. Defaults to the configured local key or '-' for ad-hoc.")
parser.add_argument("--out", type=Path, required=True)
args = parser.parse_args()
if not re.fullmatch(r"[A-Za-z0-9._-]+", args.tag) or not (args.apk or args.app or args.windows_zip):
    parser.error("Supply a release tag and at least one application")
args.out.mkdir(parents=True, exist_ok=True)
notes = args.notes.read_text().strip()
if not notes:
    parser.error("Provide release notes for the update prompt")
base = f"https://github.com/master-x9/MacDeck/releases/download/{args.tag}/"
if args.apk:
    original = "c1ff25da98e1818f0c0976a4d446cdfd72bb8615e5bfcd333bb344403d0faea0"
    verified = subprocess.run(["apksigner", "verify", "--print-certs", args.apk], capture_output=True,
                              text=True, check=True)
    signers = re.findall(r" certificate SHA-256 digest: ([0-9a-f]{64})$", verified.stdout, re.M)
    mobile = signers == ["ffcc5759006b7f25f6bea9f301eef23ff67c4c5b0e3d014463c7c9269eddae84"]
    if not mobile and signers != [original]:
        raise SystemExit("APK signer differs from the published MacDeck.apk. Check the release keystore.")
    subprocess.run(["zipalign", "-c", "-P", "16", "4", args.apk], check=True)
    badging = subprocess.check_output(["aapt", "dump", "badging", args.apk], text=True)
    app_id = "com.example.macdeck.preview" if mobile else "com.example.macdeck"
    package = re.search(rf"^package: name='{re.escape(app_id)}' versionCode='([0-9]+)' versionName='([^']+)'", badging, re.M)
    if not package or int(package[1]) <= 1 or "application-debuggable" in badging:
        raise SystemExit("Expected a non-debug MacDeck.apk newer than the original release")
    android_version = int(package[1]), package[2]

if args.app:
    pin = Path.home() / "Library/Application Support/MacDeck Signing/identity.sha1"
    identity = args.identity
    requirement = []
    if identity is None and pin.exists():
        identity = pin.read_text().strip()
        if not re.fullmatch(r"[0-9A-F]{40}", identity):
            raise SystemExit("Invalid MacDeck signing identity. Restore the original signing fingerprint.")
        requirement = ["-R", f'=identifier "com.jk.MacDeck" and certificate leaf = H"{identity}"']
    elif identity is None:
        identity = "-"
    project = Path(__file__).resolve().parents[1]
    bins = project / "Vendor/Sparkle/bin"
    info = plistlib.loads((args.app / "Contents/Info.plist").read_bytes())
    public_key = subprocess.check_output([bins / "generate_keys", "--account", "MacDeck", "-p"], text=True).strip()
    if info.get("SUPublicEDKey") != public_key:
        raise SystemExit("Built app and release signing key do not match")
    package = args.out / "MacDeck-update.zip"
    dmg = args.out / "MacDeck.dmg"
    with tempfile.TemporaryDirectory() as staging:
        app = Path(staging) / "MacDeck.app"
        subprocess.run(["ditto", args.app, app], check=True)
        resources = app / "Contents/Resources"
        resources.mkdir(parents=True, exist_ok=True)
        shutil.copy2(project / "LICENSE", resources / "LICENSE")
        plugin = project / "plugins/com.jk.macdeck.sdPlugin"
        installer = resources / "com.jk.macdeck.streamDeckPlugin"
        with zipfile.ZipFile(installer, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name in ("manifest.json", "plugin.js", "inspector.js", "inspector.html",
                         "images/action.svg", "images/key.svg", "images/plugin.png", "images/plugin@2x.png"):
                source = plugin / name
                if not source.resolve().is_relative_to(plugin.resolve()):
                    raise SystemExit("Unexpected plugin content")
                archive.write(source, f"{plugin.name}/{name}")
        shutil.copy2(installer, args.out / installer.name)
        sparkle_license = project / "Vendor/Sparkle/LICENSE"
        if sparkle_license.exists():
            shutil.copy2(sparkle_license, resources / "Sparkle-LICENSE")
        subprocess.run(["codesign", "--force", "--deep", "--sign", identity,
                        "--preserve-metadata=identifier,entitlements,flags,runtime", app], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", *requirement, app], check=True)
        entitlements = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app]))
        if entitlements.get("com.apple.security.get-task-allow"):
            raise SystemExit("Debug entitlement get-task-allow is enabled. Rebuild the MacDeck Release target.")
        subprocess.run(["ditto", "-c", "-k", "--keepParent", app, package], check=True)
        (Path(staging) / "Applications").symlink_to("/Applications")
        subprocess.run(["hdiutil", "create", "-ov", "-volname", "MacDeck", "-srcfolder", staging,
                        "-format", "UDZO", dmg], check=True)
    signature = subprocess.check_output([bins / "sign_update", "--account", "MacDeck", "-p", package], text=True).strip()
    subprocess.run([bins / "sign_update", "--account", "MacDeck", "--verify", package, signature], check=True)
    ns = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    ET.register_namespace("sparkle", ns)
    feed = ET.Element("rss", version="2.0")
    channel = ET.SubElement(feed, "channel")
    ET.SubElement(channel, "title").text = "MacDeck updates"
    item = ET.SubElement(channel, "item")
    for key, value in [("version", info["CFBundleVersion"]), ("shortVersionString", info["CFBundleShortVersionString"]),
                       ("minimumSystemVersion", info["LSMinimumSystemVersion"])]:
        ET.SubElement(item, f"{{{ns}}}{key}").text = value
    ET.SubElement(item, "description").text = notes
    ET.SubElement(item, "enclosure", {"url": base + package.name, "length": str(package.stat().st_size),
                  "type": "application/octet-stream", f"{{{ns}}}edSignature": signature})
    ET.ElementTree(feed).write(args.out / "appcast.xml", encoding="utf-8", xml_declaration=True)
    casks = args.out / "homebrew-macdeck/Casks"
    casks.mkdir(parents=True, exist_ok=True)
    (casks / "macdeck.rb").write_text(f'''cask "macdeck" do
  version {json.dumps(info["CFBundleShortVersionString"])}
  sha256 "{hashlib.sha256(dmg.read_bytes()).hexdigest()}"

  url "{base}MacDeck.dmg"
  name "MacDeck"
  desc "Wireless Stream Deck-style control deck for Android phones"
  homepage "https://macdeck.fun/"

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "MacDeck.app"

  preflight do
    if MacOS.version < MacOSVersion.new({json.dumps(info["LSMinimumSystemVersion"])})
      raise "MacDeck requires macOS #{{MacOSVersion.new({json.dumps(info["LSMinimumSystemVersion"])})}} or newer."
    end
  end
end
''')
if args.apk:
    apk = args.out / ("MacDeck-Mobile.apk" if mobile else "MacDeck.apk")
    if apk.resolve() != args.apk.resolve():
        shutil.copy2(args.apk, apk)
    manifest = dict(tag=args.tag, versionCode=android_version[0], versionName=android_version[1], notes=notes,
                    sha256=hashlib.sha256(apk.read_bytes()).hexdigest())
    (args.out / ("android-mobile-update.json" if mobile else "android-update.json")).write_text(json.dumps(manifest, indent=2))
if args.windows_zip:
    with zipfile.ZipFile(args.windows_zip) as archive:
        if not {"WinDeck.exe", ".portable", "current/WinDeck.exe", "current/sq.version"}.issubset(archive.namelist()):
            raise SystemExit("Expected a Velopack WinDeck portable ZIP")
        metadata = ET.fromstring(archive.read("current/sq.version"))
        if metadata.findtext("{*}metadata/{*}id") != "WinDeck":
            raise SystemExit("Unexpected Windows package identity")
        version = metadata.findtext("{*}metadata/{*}version")
        if not version:
            raise SystemExit("Missing Windows package version")
    package = args.out / "WinDeck-win-Portable.zip"
    if package.resolve() != args.windows_zip.resolve():
        shutil.copy2(args.windows_zip, package)
    bucket = args.out / "MacDeck-scoop/bucket"
    bucket.mkdir(parents=True, exist_ok=True)
    manifest = dict(version=version, description="Wireless control deck host for Android phones",
                    homepage="https://macdeck.fun/", license="AGPL-3.0-only",
                    architecture={"64bit": dict(url=base + package.name,
                                                hash=hashlib.sha256(package.read_bytes()).hexdigest())},
                    bin="WinDeck.exe", shortcuts=[["WinDeck.exe", "WinDeck"]])
    (bucket / "windeck.json").write_text(json.dumps(manifest, indent=2) + "\n")
