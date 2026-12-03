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
parser.add_argument("--identity", default="-", help="Mac codesign identity (default: ad-hoc)")
parser.add_argument("--out", type=Path, required=True)
args = parser.parse_args()
if not re.fullmatch(r"[A-Za-z0-9._-]+", args.tag) or not (args.apk or args.app or args.windows_zip):
    parser.error("Supply a release tag and at least one application")
args.out.mkdir(parents=True, exist_ok=True)
notes = args.notes.read_text().strip()
if not notes:
    parser.error("Provide release notes for the update prompt")
base = f"https://github.com/master-x9/MacDeck/releases/download/{args.tag}/"
if args.app:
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
        sparkle_license = project / "Vendor/Sparkle/LICENSE"
        if sparkle_license.exists():
            shutil.copy2(sparkle_license, resources / "Sparkle-LICENSE")
        subprocess.run(["codesign", "--force", "--deep", "--sign", args.identity,
                        "--preserve-metadata=identifier,entitlements,flags,runtime", app], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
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
    subprocess.run(["apksigner", "verify", args.apk], check=True)
    badging = subprocess.check_output(["aapt", "dump", "badging", args.apk], text=True)
    package = re.search(r"^package: name='com.example.macdeck' versionCode='([0-9]+)' versionName='([^']+)'", badging, re.M)
    if not package:
        raise SystemExit("Unexpected Android package metadata")
    apk = args.out / "MacDeck.apk"
    if apk.resolve() != args.apk.resolve():
        shutil.copy2(args.apk, apk)
    manifest = dict(tag=args.tag, versionCode=int(package[1]), versionName=package[2], notes=notes,
                    sha256=hashlib.sha256(apk.read_bytes()).hexdigest())
    (args.out / "android-update.json").write_text(json.dumps(manifest, indent=2))
if args.windows_zip:
    with zipfile.ZipFile(args.windows_zip) as archive:
        if "WinDeck.exe" not in archive.namelist() or ".portable" not in archive.namelist():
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
