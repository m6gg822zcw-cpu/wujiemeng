#!/usr/bin/env python3
"""Generate a dependency-free, checked-in Xcode project with stable object IDs."""
import hashlib
import pathlib
import json

ROOT = pathlib.Path(__file__).resolve().parents[1]
objects = {}

def uid(value):
    return hashlib.sha256(value.encode()).hexdigest()[:24].upper()

def obj(key, body):
    i = uid(key)
    objects[i] = "{ " + body + " };"
    return i

def q(value):
    return json.dumps(str(value), ensure_ascii=False)

def refs(values):
    return "(" + ", ".join(values) + ("," if values else "") + ")"

def settings(values):
    return "{ " + " ".join(f"{q(k) if '[' in k else k} = {q(v)};" for k, v in values.items()) + " }"

def file(path, kind, tree="<group>"):
    return obj("file:" + path, f"isa = PBXFileReference; lastKnownFileType = {kind}; path = {q(path)}; sourceTree = {q(tree)};")

def build(path, ref):
    return obj("build:" + path, f"isa = PBXBuildFile; fileRef = {ref};")

app_refs, source_builds, resource_builds = [], [], []
for path in sorted((ROOT / "App").glob("*.swift")):
    ref = file(path.name, "sourcecode.swift")
    app_refs.append(ref)
    source_builds.append(build("app:" + path.name, ref))
for name, kind in [("Bridge.h", "sourcecode.c.h"), ("Info.plist", "text.plist.xml")]:
    app_refs.append(file(name, kind))
for name, kind in [("Assets.xcassets", "folder.assetcatalog"), ("PrivacyInfo.xcprivacy", "text.plist.xml")]:
    ref = file(name, kind)
    app_refs.append(ref)
    resource_builds.append(build(name, ref))

for name,kind in [("VisionAtlas.json","text.json"),("VisionRoster.tsv","text"),("StyleArtists.tsv","text"),("StyleFeatures.json","text.json"),("NAICatalog.tsv","text"),("CatalogNotices.txt","text"),("../Extensions/huapi-distiller/library.json","text.json"),("../Extensions/huapi-distiller/NOTICE.txt","text")]:
    ref=file(name,kind)
    app_refs.append(ref)
    resource_builds.append(build("app:"+name,ref))
legacy_fixtures = []
for folder, name in [("art-style-recognition", "ArtStyleRecognition.skill"), ("nai-artist-mix", "NAIArtistMix.skill"), ("huapi-distiller", "HuaPiDistiller.zip")]:
    skill_ref = file(f"../Extensions/{folder}/{name}", "file")
    app_refs.append(skill_ref)
    legacy_fixtures.append(build("test:" + name, skill_ref))

test_ref = file("StudioTests.swift", "sourcecode.swift")
ui_ref = file("LifecycleUITests.swift", "sourcecode.swift")
test_refs = [test_ref,ui_ref]
test_resources = legacy_fixtures.copy()
for path in sorted((ROOT / "Tests").glob("*.zip")):
    ref = file(path.name, "archive.zip")
    test_refs.append(ref)
    test_resources.append(build("test:" + path.name, ref))
json_ref = file("ArtStyleRecognition.json", "text.json")
test_refs.append(json_ref)
test_resources.append(build("test:ArtStyleRecognition.json", json_ref))
ci_ref = file("InferenceCI.json", "text.json")
test_refs.append(ci_ref)
test_resources.append(build("test:InferenceCI.json", ci_ref))
zlib_ref = file("usr/lib/libz.tbd", "sourcecode.text-based-dylib-definition", "SDKROOT")
zlib_build = build("zlib", zlib_ref)

app_product = obj("product:app", 'isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = WujieAtelier.app; sourceTree = BUILT_PRODUCTS_DIR;')
test_product = obj("product:test", 'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = WujieAtelierTests.xctest; sourceTree = BUILT_PRODUCTS_DIR;')
app_group = obj("group:app", f"isa = PBXGroup; children = {refs(app_refs)}; path = App; sourceTree = {q('<group>')};")
test_group = obj("group:test", f"isa = PBXGroup; children = {refs(test_refs)}; path = Tests; sourceTree = {q('<group>')};")
ui_product = obj("product:ui", 'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = WujieAtelierUI.xctest; sourceTree = BUILT_PRODUCTS_DIR;')
products = obj("group:products", f"isa = PBXGroup; children = {refs([app_product, test_product, ui_product])}; name = Products; sourceTree = {q('<group>')};")
main_group = obj("group:main", f"isa = PBXGroup; children = {refs([app_group, test_group, zlib_ref, products])}; sourceTree = {q('<group>')};")

def phase(name, isa, builds):
    return obj("phase:" + name, f"isa = {isa}; buildActionMask = 2147483647; files = {refs(builds)}; runOnlyForDeploymentPostprocessing = 0;")

def swift_package(name, version, products):
    package = obj("package:" + name, f'isa = XCRemoteSwiftPackageReference; repositoryURL = {q("https://github.com/apple/" + name + ".git")}; requirement = {{ kind = exactVersion; version = {q(version)}; }};')
    packages.append(package)
    for product in products:
        dep = obj("product:" + product, f"isa = XCSwiftPackageProductDependency; package = {package}; productName = {q(product)};")
        dependencies.append(dep)
        libraries.append(obj("link:" + product, f"isa = PBXBuildFile; productRef = {dep};"))

packages, dependencies, libraries = [], [], []
swift_package("swift-nio", "2.81.0", ["NIOCore", "NIOPosix", "NIOHTTP1"])
swift_package("swift-nio-ssh", "0.10.0", ["NIOSSH"])

app_phases = [phase("app.sources", "PBXSourcesBuildPhase", source_builds),
              phase("app.frameworks", "PBXFrameworksBuildPhase", [zlib_build] + libraries),
              phase("app.resources", "PBXResourcesBuildPhase", resource_builds)]
test_phases = [phase("test.sources", "PBXSourcesBuildPhase", [build("test:swift", test_ref)]),
               phase("test.frameworks", "PBXFrameworksBuildPhase", []),
               phase("test.resources", "PBXResourcesBuildPhase", test_resources)]

def configs(scope, common):
    result = []
    for mode in ("Debug", "Release"):
        values = dict(common)
        values.update(SWIFT_OPTIMIZATION_LEVEL="-Onone" if mode == "Debug" else "-O",
                      DEBUG_INFORMATION_FORMAT="dwarf" if mode == "Debug" else "dwarf-with-dsym")
        if mode == "Debug":
            values["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUG $(inherited)"
            values["ENABLE_TESTABILITY"] = "YES"
        result.append(obj(f"config:{scope}:{mode}", f"isa = XCBuildConfiguration; buildSettings = {settings(values)}; name = {mode};"))
    return obj(f"configs:{scope}", f"isa = XCConfigurationList; buildConfigurations = {refs(result)}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;")

project_configs = configs("project", {
    "SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "SWIFT_VERSION": "5.0",
    "CLANG_ENABLE_MODULES": "YES", "CLANG_ENABLE_OBJC_ARC": "YES", "SWIFT_STRICT_CONCURRENCY": "minimal",
})
app_configs = configs("app", {
    "PRODUCT_NAME": "$(TARGET_NAME)", "PRODUCT_BUNDLE_IDENTIFIER": "com.wujie.artiststudio",
    "INFOPLIST_FILE": "App/Info.plist", "TARGETED_DEVICE_FAMILY": "1,2", "CODE_SIGN_STYLE": "Automatic",
    "CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]": "Tests/Simulator.entitlements",
    "SWIFT_OBJC_BRIDGING_HEADER": "App/Bridge.h", "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
    "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator", "SUPPORTS_MACCATALYST": "NO",
})
test_configs = configs("test", {
    "PRODUCT_NAME": "$(TARGET_NAME)", "PRODUCT_BUNDLE_IDENTIFIER": "com.wujie.artiststudio.tests",
    "GENERATE_INFOPLIST_FILE": "YES", "TARGETED_DEVICE_FAMILY": "1,2",
    "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/WujieAtelier.app/WujieAtelier", "BUNDLE_LOADER": "$(TEST_HOST)",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks @loader_path/Frameworks",
})
app_id, test_id, project_id = uid("target:app"), uid("target:test"), uid("project")
proxy = obj("proxy:app", f"isa = PBXContainerItemProxy; containerPortal = {project_id}; proxyType = 1; remoteGlobalIDString = {app_id}; remoteInfo = WujieAtelier;")
dependency = obj("dependency:app", f"isa = PBXTargetDependency; target = {app_id}; targetProxy = {proxy};")
obj("target:app", f'isa = PBXNativeTarget; buildConfigurationList = {app_configs}; buildPhases = {refs(app_phases)}; buildRules = (); dependencies = (); packageProductDependencies = {refs(dependencies)}; name = WujieAtelier; productName = WujieAtelier; productReference = {app_product}; productType = "com.apple.product-type.application";')
obj("target:test", f'isa = PBXNativeTarget; buildConfigurationList = {test_configs}; buildPhases = {refs(test_phases)}; buildRules = (); dependencies = {refs([dependency])}; name = WujieAtelierTests; productName = WujieAtelierTests; productReference = {test_product}; productType = "com.apple.product-type.bundle.unit-test";')
ui_id = uid("target:ui")
ui_configs = configs("ui", {
    "PRODUCT_NAME": "$(TARGET_NAME)", "PRODUCT_BUNDLE_IDENTIFIER": "com.wujie.artiststudio.ui",
    "GENERATE_INFOPLIST_FILE": "YES", "TARGETED_DEVICE_FAMILY": "1,2",
    "TEST_TARGET_NAME": "WujieAtelier",
    "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks @loader_path/Frameworks",
})
ui_phases = [phase("ui.sources","PBXSourcesBuildPhase",[build("ui:swift",ui_ref)]),
             phase("ui.frameworks","PBXFrameworksBuildPhase",[]),phase("ui.resources","PBXResourcesBuildPhase",[])]
ui_proxy = obj("proxy:ui", f"isa = PBXContainerItemProxy; containerPortal = {project_id}; proxyType = 1; remoteGlobalIDString = {app_id}; remoteInfo = WujieAtelier;")
ui_dep = obj("dependency:ui", f"isa = PBXTargetDependency; target = {app_id}; targetProxy = {ui_proxy};")
obj("target:ui",f'isa = PBXNativeTarget; buildConfigurationList = {ui_configs}; buildPhases = {refs(ui_phases)}; buildRules = (); dependencies = {refs([ui_dep])}; name = WujieAtelierUI; productName = WujieAtelierUI; productReference = {ui_product}; productType = "com.apple.product-type.bundle.ui-testing";')
obj("project", f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 1600; TargetAttributes = {{ {ui_id} = {{ CreatedOnToolsVersion = 16.0; TestTargetID = {app_id}; }}; {app_id} = {{ CreatedOnToolsVersion = 16.0; }}; {test_id} = {{ CreatedOnToolsVersion = 16.0; TestTargetID = {app_id}; }}; }}; }}; buildConfigurationList = {project_configs}; compatibilityVersion = "Xcode 14.0"; developmentRegion = "zh-Hans"; hasScannedForEncodings = 0; knownRegions = ("zh-Hans", en, Base); packageReferences = {refs(packages)}; mainGroup = {main_group}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = {refs([app_id, test_id, ui_id])};')
pbx = "// !$*UTF8*$!\n{\n archiveVersion = 1;\n classes = {};\n objectVersion = 56;\n objects = {\n"
pbx += "\n".join(f"  {i} = {body}" for i, body in objects.items())
pbx += f"\n }};\n rootObject = {project_id};\n}}\n"
(ROOT / "WujieAtelier.xcodeproj/project.pbxproj").write_text(pbx)
scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
 <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
  <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
   <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="WujieAtelier.app" BlueprintName="WujieAtelier" ReferencedContainer="container:WujieAtelier.xcodeproj"/>
  </BuildActionEntry>
 </BuildActionEntries></BuildAction>
 <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
  <Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_id}" BuildableName="WujieAtelierTests.xctest" BlueprintName="WujieAtelierTests" ReferencedContainer="container:WujieAtelier.xcodeproj"/></TestableReference>
    <TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ui_id}" BuildableName="WujieAtelierUI.xctest" BlueprintName="WujieAtelierUI" ReferencedContainer="container:WujieAtelier.xcodeproj"/></TestableReference></Testables>
 </TestAction>
 <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
  <BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="WujieAtelier.app" BlueprintName="WujieAtelier" ReferencedContainer="container:WujieAtelier.xcodeproj"/></BuildableProductRunnable>
 </LaunchAction>
 <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
  <BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="WujieAtelier.app" BlueprintName="WujieAtelier" ReferencedContainer="container:WujieAtelier.xcodeproj"/></BuildableProductRunnable>
 </ProfileAction>
 <AnalyzeAction buildConfiguration="Debug"/>
 <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
'''
(ROOT / "WujieAtelier.xcodeproj/xcshareddata/xcschemes/WujieAtelier.xcscheme").write_text(scheme)
print("Generated Xcode project:", len(objects), "objects")
