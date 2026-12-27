#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."

out="${BUILD_DIR:-.build}/verification"
mkdir -p "$out"
swiftc -parse-as-library -whole-module-optimization \
  Sources/CeylonCore/*.swift Shared/*.swift Helper/PowerSettings.swift \
  Ceylon/{ApplicationsFolder,AutomaticActivityMonitor,AwakeModel,CustomAgentCommand,CustomAgentMonitor,DisplayBrightness,HelperClient,LidMonitor,Log,PowerAssertions,PowerSourceMonitor,Relaunch,Updater}.swift \
  Tools/VerifyReliability.swift -o "$out/VerifyReliability"
"$out/VerifyReliability" "$@"
