#!/usr/bin/env python3
"""Writes StemDJ.xcodeproj (project.pbxproj + shared scheme) from the files
under StemDJ/. Run it after adding or removing source files:

    python3 scripts/gen_xcodeproj.py

Plain Python, no XcodeGen needed. IDs are derived from paths, so the output is
stable and diffs stay small.
"""
import hashlib
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = "StemDJ"
NAME = "StemDJ"

FILE_TYPES = {
    ".swift": "sourcecode.swift",
    ".cpp": "sourcecode.cpp.cpp",
    ".h": "sourcecode.c.h",
    ".plist": "text.plist.xml",
    ".md": "net.daringfireball.markdown",
    ".txt": "text",
    ".entitlements": "text.plist.entitlements",
    ".xcprivacy": "text.xml",
}
COMPILED = {".swift", ".cpp"}
RESOURCES = {".xcprivacy"}  # copied into the app (privacy manifest)


def oid(*parts):
    return hashlib.md5("/".join(parts).encode()).hexdigest()[:24].upper()


def q(v):
    v = str(v)
    if v and all(c.isalnum() or c in "_./$" for c in v):
        return v
    return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'


def settings(d, indent):
    pad = "\t" * indent
    out = []
    for k in sorted(d):
        v = d[k]
        if isinstance(v, list):
            items = "".join(f"{pad}\t{q(x)},\n" for x in v)
            out.append(f"{pad}{k} = (\n{items}{pad});\n")
        else:
            out.append(f"{pad}{k} = {q(v)};\n")
    return "".join(out)


# ---- collect files
groups = {}  # rel dir -> (children dirs, files)
for dirpath, dirnames, filenames in os.walk(os.path.join(ROOT, SRC)):
    dirnames[:] = sorted(d for d in dirnames if not d.endswith(".xcassets"))
    rel = os.path.relpath(dirpath, ROOT)
    files = sorted(f for f in filenames if os.path.splitext(f)[1] in FILE_TYPES)
    groups[rel] = ([os.path.join(rel, d) for d in dirnames], [os.path.join(rel, f) for f in files])

objs = []
sources = []
resources = []
for rel, (subdirs, files) in sorted(groups.items()):
    for f in files:
        ext = os.path.splitext(f)[1]
        objs.append(f"\t\t{oid('ref', f)} /* {os.path.basename(f)} */ = {{isa = PBXFileReference; "
                     f"lastKnownFileType = {FILE_TYPES[ext]}; path = {q(os.path.basename(f))}; sourceTree = \"<group>\"; }};\n")
        if ext in COMPILED and not f.endswith("Info.plist"):
            sources.append(f)
        if ext in RESOURCES:
            resources.append(f)
    children = [oid("group", d) for d in subdirs] + [oid("ref", f) for f in files]
    if rel == SRC and os.path.isdir(os.path.join(ROOT, SRC, "Assets.xcassets")):
        children.append(oid("ref", f"{SRC}/Assets.xcassets"))
    kids = "".join(f"\t\t\t\t{c},\n" for c in children)
    objs.append(f"\t\t{oid('group', rel)} = {{isa = PBXGroup; children = (\n{kids}\t\t\t); "
                f"path = {q(os.path.basename(rel))}; sourceTree = \"<group>\"; }};\n")

for f in sources:
    # Third-party code (demucs.onnx, ...): its warnings are not ours to fix.
    extra = ' settings = {COMPILER_FLAGS = "-w"; };' if "/third_party/" in f else ""
    objs.append(f"\t\t{oid('build', f)} /* {os.path.basename(f)} in Sources */ = {{isa = PBXBuildFile; "
                f"fileRef = {oid('ref', f)};{extra} }};\n")

for f in resources:
    objs.append(f"\t\t{oid('build', f)} /* {os.path.basename(f)} in Resources */ = {{isa = PBXBuildFile; "
                f"fileRef = {oid('ref', f)}; }};\n")

# Asset catalog (app icon) as one resource.
ASSETS = f"{SRC}/Assets.xcassets"
AS_REF, AS_BUILD = oid("ref", ASSETS), oid("build", ASSETS)
objs.append(f"\t\t{AS_REF} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; "
            f"path = Assets.xcassets; sourceTree = \"<group>\"; }};\n")
objs.append(f"\t\t{AS_BUILD} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {AS_REF}; }};\n")

# ONNX Runtime (scripts/fetch_vendor.sh puts it in Vendor/, not in git).
ORT_REF, ORT_BUILD, FW_GROUP = oid("ref", "Vendor/onnxruntime.xcframework"), oid("build", "ort"), oid("group", "Frameworks")
objs.append(f"\t\t{ORT_REF} /* onnxruntime.xcframework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.xcframework; "
            f"name = onnxruntime.xcframework; path = Vendor/onnxruntime.xcframework; sourceTree = SOURCE_ROOT; }};\n")
objs.append(f"\t\t{ORT_BUILD} /* onnxruntime.xcframework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {ORT_REF}; }};\n")
objs.append(f"\t\t{FW_GROUP} = {{isa = PBXGroup; children = (\n\t\t\t\t{ORT_REF},\n\t\t\t); name = Frameworks; "
            f"sourceTree = \"<group>\"; }};\n")

# Swift packages: none now (WhisperKit was replaced by SenseVoice, Engine/sensevoice.cpp,
# on the ONNX Runtime above). Entries: (name, repository URL, minimum version).
PACKAGES = []
pkg_refs, pkg_deps, pkg_builds = [], [], []
for name, url, ver in PACKAGES:
    ref, dep, bld = oid("pkg", name), oid("pkgdep", name), oid("pkgbuild", name)
    pkg_refs.append(ref); pkg_deps.append(dep); pkg_builds.append(bld)
    objs.append(f"\t\t{ref} /* XCRemoteSwiftPackageReference \"{name}\" */ = {{isa = XCRemoteSwiftPackageReference; "
                f"repositoryURL = \"{url}\"; requirement = {{kind = upToNextMajorVersion; minimumVersion = {ver}; }}; }};\n")
    objs.append(f"\t\t{dep} /* {name} */ = {{isa = XCSwiftPackageProductDependency; package = {ref}; productName = {name}; }};\n")
    objs.append(f"\t\t{bld} /* {name} in Frameworks */ = {{isa = PBXBuildFile; productRef = {dep}; }};\n")

PRODUCT = oid("product")
MAIN = oid("main-group")
PRODUCTS = oid("products-group")
TARGET = oid("target")
PROJECT = oid("project")
SRC_PHASE, FW_PHASE, RES_PHASE = oid("phase-src"), oid("phase-fw"), oid("phase-res")
VER_PHASE = oid("phase-version")
P_LIST, T_LIST = oid("list-project"), oid("list-target")

objs.append(f"\t\t{PRODUCT} /* {NAME}.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; "
            f"includeInIndex = 0; path = {NAME}.app; sourceTree = BUILT_PRODUCTS_DIR; }};\n")
objs.append(f"\t\t{MAIN} = {{isa = PBXGroup; children = (\n\t\t\t\t{oid('group', SRC)},\n\t\t\t\t{FW_GROUP},\n\t\t\t\t{PRODUCTS},\n\t\t\t); "
            f"sourceTree = \"<group>\"; }};\n")
objs.append(f"\t\t{PRODUCTS} = {{isa = PBXGroup; children = (\n\t\t\t\t{PRODUCT},\n\t\t\t); name = Products; "
            f"sourceTree = \"<group>\"; }};\n")

src_files = "".join(f"\t\t\t\t{oid('build', f)},\n" for f in sources)
objs.append(f"\t\t{SRC_PHASE} = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (\n{src_files}\t\t\t); "
            f"runOnlyForDeploymentPostprocessing = 0; }};\n")
fw_files = "".join(f"\t\t\t\t{b},\n" for b in [ORT_BUILD] + pkg_builds)
objs.append(f"\t\t{FW_PHASE} = {{isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (\n{fw_files}\t\t\t); "
            f"runOnlyForDeploymentPostprocessing = 0; }};\n")
res_files = "".join(f"\t\t\t\t{b},\n" for b in [AS_BUILD] + [oid('build', f) for f in resources])
objs.append(f"\t\t{RES_PHASE} = {{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (\n{res_files}\t\t\t); "
            f"runOnlyForDeploymentPostprocessing = 0; }};\n")

# Build number = number of git commits, commit id in StemDJCommit: every
# upload to TestFlight gets a new, increasing build number by itself.
VER_SCRIPT = ('set -e\\n'
              'N=$(git -C \\"$SRCROOT\\" rev-list --count HEAD 2>/dev/null || echo 1)\\n'
              'C=$(git -C \\"$SRCROOT\\" rev-parse --short=7 HEAD 2>/dev/null || echo local)\\n'
              'P=\\"$TARGET_BUILD_DIR/$INFOPLIST_PATH\\"\\n'
              '/usr/libexec/PlistBuddy -c \\"Set :CFBundleVersion $N\\" \\"$P\\"\\n'
              '/usr/libexec/PlistBuddy -c \\"Set :StemDJCommit $C\\" \\"$P\\"\\n')
objs.append(f"\t\t{VER_PHASE} /* Build number */ = {{isa = PBXShellScriptBuildPhase; alwaysOutOfDate = 1; buildActionMask = 2147483647; "
            f"files = (\n\t\t\t); inputPaths = (\n\t\t\t); name = \"Build number from git\"; outputPaths = (\n\t\t\t); "
            f"runOnlyForDeploymentPostprocessing = 0; shellPath = /bin/sh; shellScript = \"{VER_SCRIPT}\"; }};\n")

objs.append(f"\t\t{TARGET} /* {NAME} */ = {{isa = PBXNativeTarget; buildConfigurationList = {T_LIST}; "
            f"buildPhases = (\n\t\t\t\t{SRC_PHASE},\n\t\t\t\t{FW_PHASE},\n\t\t\t\t{RES_PHASE},\n\t\t\t\t{VER_PHASE},\n\t\t\t); buildRules = (\n\t\t\t); "
            f"dependencies = (\n\t\t\t); name = {NAME}; packageProductDependencies = (\n" + "".join(f"\t\t\t\t{d},\n" for d in pkg_deps) + "\t\t\t); "
            f"productName = {NAME}; productReference = {PRODUCT}; "
            f"productType = \"com.apple.product-type.application\"; }};\n")

objs.append(f"\t\t{PROJECT} = {{isa = PBXProject; attributes = {{BuildIndependentTargetsInParallel = 1; "
            f"LastSwiftUpdateCheck = 1500; LastUpgradeCheck = 1500; TargetAttributes = {{{TARGET} = {{CreatedOnToolsVersion = 15.0; }}; }}; }}; "
            f"buildConfigurationList = {P_LIST}; compatibilityVersion = \"Xcode 14.0\"; developmentRegion = en; "
            f"hasScannedForEncodings = 0; knownRegions = (\n\t\t\t\ten,\n\t\t\t\tBase,\n\t\t\t\t\"zh-Hant\",\n\t\t\t); "
            f"mainGroup = {MAIN}; packageReferences = (\n" + "".join(f"\t\t\t\t{r},\n" for r in pkg_refs) + "\t\t\t); "
            f"productRefGroup = {PRODUCTS}; projectDirPath = \"\"; projectRoot = \"\"; "
            f"targets = (\n\t\t\t\t{TARGET},\n\t\t\t); }};\n")

common = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "CLANG_CXX_LANGUAGE_STANDARD": "c++17",
    "CLANG_CXX_LIBRARY": "libc++",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "COPY_PHASE_STRIP": "NO",
    "ENABLE_STRICT_OBJC_MSGSEND": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "GCC_NO_COMMON_BLOCKS": "YES",
    "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
    "SDKROOT": "iphoneos",
}
proj_cfg = {
    "Debug": {**common, "DEBUG_INFORMATION_FORMAT": "dwarf", "ENABLE_TESTABILITY": "YES", "GCC_OPTIMIZATION_LEVEL": "0",
              "ONLY_ACTIVE_ARCH": "YES", "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG", "SWIFT_OPTIMIZATION_LEVEL": "-Onone"},
    # Audio DSP is far too slow unoptimised: -O2 for C++ even in Debug would be
    # nicer, but Release is what build_local.sh installs.
    "Release": {**common, "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym", "GCC_OPTIMIZATION_LEVEL": "s",
                "SWIFT_COMPILATION_MODE": "wholemodule", "SWIFT_OPTIMIZATION_LEVEL": "-O", "VALIDATE_PRODUCT": "YES"},
}
target_cfg = {
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "ENABLE_USER_SCRIPT_SANDBOXING": "NO",  # the build-number script edits the built Info.plist
    "CODE_SIGN_STYLE": "Automatic",
    # Increased Memory Limit (separation). If signing with your Apple ID refuses
    # it, build with STEMDJ_NO_ENTITLEMENTS=1 (build_local.sh) or clear this.
    "CODE_SIGN_ENTITLEMENTS": f"{SRC}/StemDJ.entitlements",
    "CURRENT_PROJECT_VERSION": "1",
    "DEVELOPMENT_TEAM": "",
    "ENABLE_PREVIEWS": "YES",
    "GCC_PREPROCESSOR_DEFINITIONS": ["$(inherited)", "NDEBUG=1"],  # Eigen bounds checks off (much faster)
    "HEADER_SEARCH_PATHS": ["$(inherited)", "$(SRCROOT)/Vendor/eigen", "$(SRCROOT)/Vendor/ort-include"],
    "OTHER_LDFLAGS": ["$(inherited)", "-framework", "CoreML", "-lc++"],
    "INFOPLIST_FILE": f"{SRC}/Info.plist",
    "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
    "MARKETING_VERSION": "1.0",
    "PRODUCT_BUNDLE_IDENTIFIER": "com.znikang.stemdj",
    "PRODUCT_NAME": "$(TARGET_NAME)",
    "STEMDJ_COMMIT": "local",
    "SWIFT_EMIT_LOC_STRINGS": "NO",
    "SWIFT_OBJC_BRIDGING_HEADER": f"{SRC}/StemDJ-Bridging-Header.h",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": "1",
}
cfg_ids = {}
for scope, cfgs in (("project", proj_cfg), ("target", {k: target_cfg for k in proj_cfg})):
    for name, s in cfgs.items():
        i = oid("cfg", scope, name)
        cfg_ids.setdefault(scope, []).append(i)
        objs.append(f"\t\t{i} /* {name} */ = {{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {{\n"
                    f"{settings(s, 4)}\t\t\t}};\n\t\t\tname = {name};\n\t\t}};\n")
for lst, scope in ((P_LIST, "project"), (T_LIST, "target")):
    ids = "".join(f"\t\t\t\t{i},\n" for i in cfg_ids[scope])
    objs.append(f"\t\t{lst} = {{isa = XCConfigurationList; buildConfigurations = (\n{ids}\t\t\t); "
                f"defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};\n")

pbx = ("// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n\tobjectVersion = 56;\n\tobjects = {\n\n"
       + "".join(objs) + f"\t}};\n\trootObject = {PROJECT};\n}}\n")

proj = os.path.join(ROOT, f"{NAME}.xcodeproj")
os.makedirs(os.path.join(proj, "xcshareddata", "xcschemes"), exist_ok=True)
with open(os.path.join(proj, "project.pbxproj"), "w") as f:
    f.write(pbx)

ref = (f'<BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{TARGET}" '
       f'BuildableName = "{NAME}.app" BlueprintName = "{NAME}" ReferencedContainer = "container:{NAME}.xcodeproj"></BuildableReference>')
scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1500" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            {ref}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
   </TestAction>
   <LaunchAction buildConfiguration = "Release" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         {ref}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         {ref}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
'''
with open(os.path.join(proj, "xcshareddata", "xcschemes", f"{NAME}.xcscheme"), "w") as f:
    f.write(scheme)
print(f"wrote {NAME}.xcodeproj: {len(sources)} sources")
