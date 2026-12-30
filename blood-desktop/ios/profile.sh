#!/bin/bash
# Gets a development profile for the iPhone app and prints its path. A free
# Apple team gets profiles only from Xcode's automatic signing, so this signs
# an empty app with the same bundle ID and takes the profile Xcode embeds in it.
# usage: TEAM=TEAM_ID [DEVICE=UDID] blood-desktop/ios/profile.sh OUT_DIR
#   TEAM     the Apple team ID, such as a Personal Team's
#   DEVICE   a connected iPhone, which Xcode registers with the team; the
#            default lets Xcode use the devices the team has
# Xcode must be signed in to the team's Apple account. Free profiles last 7 days.
set -euo pipefail
: "${TEAM:?set TEAM to the Apple team ID}"
bundle=${BUNDLE_ID:-dev.sanguine.blood}
mkdir -p "$1"
out=$(cd "$1" && pwd)
project=$out/Stub.xcodeproj
mkdir -p "$project/xcshareddata/xcschemes"
echo 'int main(void) { return 0; }' > "$out/main.m"
cat > "$project/project.pbxproj" <<EOF
// !\$*UTF8*\$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {
		5A0000000000000000000001 = {isa = PBXBuildFile; fileRef = 5A0000000000000000000002; };
		5A0000000000000000000002 = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.objc; path = main.m; sourceTree = "<group>"; };
		5A0000000000000000000003 = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Stub.app; sourceTree = BUILT_PRODUCTS_DIR; };
		5A0000000000000000000004 = {isa = PBXGroup; children = (5A0000000000000000000002, 5A0000000000000000000005, ); sourceTree = "<group>"; };
		5A0000000000000000000005 = {isa = PBXGroup; children = (5A0000000000000000000003, ); name = Products; sourceTree = "<group>"; };
		5A0000000000000000000006 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (5A0000000000000000000001, ); runOnlyForDeploymentPostprocessing = 0; };
		5A0000000000000000000007 = {isa = PBXNativeTarget; buildConfigurationList = 5A0000000000000000000009; buildPhases = (5A0000000000000000000006, ); buildRules = (); dependencies = (); name = Stub; productName = Stub; productReference = 5A0000000000000000000003; productType = "com.apple.product-type.application"; };
		5A0000000000000000000008 = {isa = PBXProject; attributes = {LastUpgradeCheck = 1500; }; buildConfigurationList = 5A000000000000000000000A; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base, ); mainGroup = 5A0000000000000000000004; productRefGroup = 5A0000000000000000000005; projectDirPath = ""; projectRoot = ""; targets = (5A0000000000000000000007, ); };
		5A0000000000000000000009 = {isa = XCConfigurationList; buildConfigurations = (5A000000000000000000000C, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
		5A000000000000000000000A = {isa = XCConfigurationList; buildConfigurations = (5A000000000000000000000B, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
		5A000000000000000000000B = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 17.4; }; name = Debug; };
		5A000000000000000000000C = {isa = XCBuildConfiguration; buildSettings = {CODE_SIGN_STYLE = Automatic; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_UILaunchScreen_Generation = YES; PRODUCT_BUNDLE_IDENTIFIER = "$bundle"; PRODUCT_NAME = Stub; TARGETED_DEVICE_FAMILY = 1; }; name = Debug; };
	};
	rootObject = 5A0000000000000000000008;
}
EOF
cat > "$project/xcshareddata/xcschemes/Stub.xcscheme" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1500" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "NO" buildForRunning = "YES" buildForProfiling = "NO" buildForArchiving = "NO" buildForAnalyzing = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "5A0000000000000000000007" BuildableName = "Stub.app" BlueprintName = "Stub" ReferencedContainer = "container:Stub.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction buildConfiguration = "Debug">
   </LaunchAction>
</Scheme>
EOF
destination=generic/platform=iOS
if [[ -n ${DEVICE:-} ]]; then destination=id=$DEVICE; fi
if ! xcodebuild -project "$project" -scheme Stub -configuration Debug -destination "$destination" \
    -derivedDataPath "$out/build" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    DEVELOPMENT_TEAM="$TEAM" build >"$out/xcodebuild.log" 2>&1; then
  tail -20 "$out/xcodebuild.log" >&2
  echo "profile.sh: Xcode could not sign for $bundle in team $TEAM; see $out/xcodebuild.log" >&2
  exit 1
fi
profile=$out/build/Build/Products/Debug-iphoneos/Stub.app/embedded.mobileprovision
[[ -f $profile ]] || { echo "profile.sh: Xcode embedded no profile; see $out/xcodebuild.log" >&2; exit 1; }
echo "$profile"
