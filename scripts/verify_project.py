#!/usr/bin/env python3
"""Portable static checks. This does not replace xcodebuild or device testing."""
import json
import pathlib
import plistlib
import re
import shutil
import subprocess
import xml.etree.ElementTree as ET
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
checks = []
def check(label, condition):
    if not condition:
        raise AssertionError(label)
    checks.append(label)

project = (ROOT / "WujieAtelier.xcodeproj/project.pbxproj").read_text()
defined = set(re.findall(r"^\s*([A-F0-9]{24}) = \{", project, re.M))
referenced = set(re.findall(r"\b[A-F0-9]{24}\b", project))
check("All PBX object references resolve", referenced <= defined)
app_resources=next(line for line in project.splitlines() if "isa = PBXResourcesBuildPhase;" in line and "FD57E9B16885BEBF76EEE08F" in line) if "FD57E9B16885BEBF76EEE08F" in project else ""
def app_includes(resource):
    ref=next(line.split()[0] for line in project.splitlines() if 'path = "'+resource+'"' in line)
    build=next(line.split()[0] for line in project.splitlines() if 'fileRef = '+ref+';' in line)
    return build in app_resources
check("Native HuaPi data and notice",all(app_includes("../Extensions/huapi-distiller/"+x) for x in ["library.json","NOTICE.txt"]))
check("Legacy module packages only used as test fixtures",not any(app_includes(x) for x in ["../Extensions/art-style-recognition/ArtStyleRecognition.skill","../Extensions/nai-artist-mix/NAIArtistMix.skill","../Extensions/huapi-distiller/HuaPiDistiller.zip"]))
for f in sorted((ROOT / "App").glob("*.swift")):
    check("Source included: " + f.name, f'path = "{f.name}"' in project)
for f in [ROOT / "App/Info.plist", ROOT / "App/PrivacyInfo.xcprivacy"]:
    check("Valid plist: " + f.name, isinstance(plistlib.loads(f.read_bytes()), dict))
scheme = ROOT / "WujieAtelier.xcodeproj/xcshareddata/xcschemes/WujieAtelier.xcscheme"
parsed = ET.parse(scheme)
check("Shared scheme resolves", all(x.attrib["BlueprintIdentifier"] in defined for x in parsed.iter("BuildableReference")))
check("Shared scheme has unit tests", len(list(parsed.iter("TestableReference"))) == 2)
icon = ROOT / "App/Assets.xcassets/AppIcon.appiconset"
asset = json.loads((icon / "Contents.json").read_text())
check("App icon asset resolves", all((icon / i["filename"]).exists() for i in asset["images"]))
for name in ["stored", "deflated", "descriptor"]:
    with zipfile.ZipFile(ROOT / "Tests" / (name + ".zip")) as z:
        check("Valid ZIP fixture: " + name, z.testzip() is None)
with zipfile.ZipFile(ROOT / "Tests/corrupt.zip") as z:
    try:
        corrupt = z.testzip() is not None
    except Exception:
        corrupt = True
    check("Corrupt fixture really fails", corrupt)
for script in ["build-unsigned.sh", "test-ios.sh"]:
    subprocess.run(["bash", "-n", str(ROOT / "scripts" / script)], check=True)
    checks.append("Shell syntax: " + script)
workflow = (ROOT / ".github/workflows/ios-ipa.yml").read_text()
check("Workflow runs tests before building IPA", workflow.index("scripts/test-inference-ssh.sh") < workflow.index("scripts/build-unsigned.sh"))
check("Workflow uploads real IPA only", "if-no-files-found: error" in workflow)
check("No distribution certificate packaged", not any(ROOT.rglob("*.p12")))
check("No provisioning profile packaged", not any(ROOT.rglob("*.mobileprovision")))
if shutil.which("node"):
    subprocess.run(["node", str(ROOT / "scripts/test_dom.cjs")], check=True)
    checks.append("DOM extraction contract")
try:
    from openstep_parser import OpenStepDecoder
except ImportError:
    pass
else:
    parsed_project = OpenStepDecoder.ParseFromString(project)
    check("OpenStep PBX project parses", parsed_project["objects"][parsed_project["rootObject"]]["isa"] == "PBXProject")
try:
    from tree_sitter import Language, Parser
    import tree_sitter_swift
except ImportError:
    print("NOTE: Swift syntax parser unavailable. Xcode compilation remains the authority.")
else:
    parser = Parser(Language(tree_sitter_swift.language()))
    for f in sorted(ROOT.rglob("*.swift")):
        tree = parser.parse(f.read_bytes())
        errors = []
        def visit(node):
            if node.type == "ERROR" or node.is_missing:
                errors.append((node.type, node.start_point))
            for child in node.children:
                visit(child)
        visit(tree.root_node)
        check("Swift syntax tree: " + f.name, not errors)
for item in checks:
    print("PASS", item)
print(f"\n{len(checks)} static checks passed. Native iOS compilation/tests were NOT run by this script.")
