#!/usr/bin/env bash
# Integration check with synthetic data in an isolated directory.
set -euo pipefail
publisher=deploy/memora-publish-apk
sandbox=$(mktemp -d)
export MEMORA_APK_ROOT="$sandbox/public" MEMORA_APK_INCOMING="$sandbox/staging"
# The runner discards the temporary sandbox with the job.
publish() { bash "$publisher" "$@"; }
stage() {
  local v=$1 code=$2 with_arm64=${3:-false} src="$MEMORA_APK_INCOMING/$1"
  printf 'test data %s' "$v" > "$src/app-release.apk"
  hash=$(sha256sum "$src/app-release.apk" | cut -d' ' -f1)
  size=$(stat -c%s "$src/app-release.apk")
  if [[ "$with_arm64" == true ]]; then
    printf 'arm64 data %s' "$v" > "$src/app-arm64-v8a-release.apk"
    arm64_hash=$(sha256sum "$src/app-arm64-v8a-release.apk" | cut -d' ' -f1)
    arm64_size=$(stat -c%s "$src/app-arm64-v8a-release.apk")
    cat > "$src/latest.json" <<EOF
{"schemaVersion":1,"platform":"android","channel":"stable","version":"$v","versionCode":$code,
"size":$size,"sha256":"$hash","serverUrl":"https://api.memora.wang/downloads/android/releases/v$v/Memora-v$v.apk",
"githubUrl":"https://github.com/JasonZhang453625/memora/releases/download/v$v/app-release.apk",
"abis":{"arm64-v8a":{"size":$arm64_size,"sha256":"$arm64_hash",
"serverUrl":"https://api.memora.wang/downloads/android/releases/v$v/Memora-v$v-arm64-v8a.apk",
"githubUrl":"https://github.com/JasonZhang453625/memora/releases/download/v$v/app-arm64-v8a-release.apk"}}}
EOF
  else
    cat > "$src/latest.json" <<EOF
{"schemaVersion":1,"platform":"android","channel":"stable","version":"$v","versionCode":$code,
"size":$size,"sha256":"$hash","serverUrl":"https://api.memora.wang/downloads/android/releases/v$v/Memora-v$v.apk",
"githubUrl":"https://github.com/JasonZhang453625/memora/releases/download/v$v/app-release.apk"}
EOF
  fi
}
publish prepare 1.0.0
stage 1.0.0 10000 false
publish verify 1.0.0 "$hash" "$size"
publish activate 1.0.0 "$hash" "$size"
publish prepare 1.0.1
seed="$MEMORA_APK_INCOMING/1.0.1/app-release.apk"
cmp "$MEMORA_APK_ROOT/latest.apk" "$seed"
[[ ! "$seed" -ef "$MEMORA_APK_ROOT/latest.apk" ]]
printf partial > "$seed"
publish prepare 1.0.1
[[ $(cat "$seed") == partial ]]
stage 1.0.1 10001 true
if publish activate 1.0.1 "$hash" 1; then exit 1; fi
[[ $(cat "$MEMORA_APK_ROOT/latest.apk") == 'test data 1.0.0' ]]
# Tampered arm64 artifact must fail verification.
printf tampered > "$MEMORA_APK_INCOMING/1.0.1/app-arm64-v8a-release.apk"
if publish verify 1.0.1 "$hash" "$size"; then exit 1; fi
stage 1.0.1 10001 true
publish verify 1.0.1 "$hash" "$size"
publish activate 1.0.1 "$hash" "$size"
[[ $(cat "$MEMORA_APK_ROOT/latest-arm64-v8a.apk") == 'arm64 data 1.0.1' ]]
# Next prepare seeds both universal and arm64 delta bases.
publish prepare 1.0.2
cmp "$MEMORA_APK_ROOT/latest-arm64-v8a.apk" "$MEMORA_APK_INCOMING/1.0.2/app-arm64-v8a-release.apk"
if publish prepare 1.0.0; then exit 1; fi
[[ $(cat "$MEMORA_APK_ROOT/latest.apk") == 'test data 1.0.1' ]]
# Activating a third version prunes releases older than the latest 2.
stage 1.0.2 10002 true
publish verify 1.0.2 "$hash" "$size"
publish activate 1.0.2 "$hash" "$size"
[[ -d "$MEMORA_APK_ROOT/releases/v1.0.2" ]]
[[ -d "$MEMORA_APK_ROOT/releases/v1.0.1" ]]
[[ ! -e "$MEMORA_APK_ROOT/releases/v1.0.0" ]]
echo 'Publisher checks passed'
