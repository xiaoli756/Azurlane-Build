#!/usr/bin/env bash
# 自测：只验证字符串/smali/manifest 的变换逻辑，不依赖 java/7z
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SELF_DIR/merge_build.sh"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
FAIL=0
chk() { if [ "$1" = "$2" ]; then echo "PASS: $3"; else echo "FAIL: $3"; echo "  expected=[$2] actual=[$1]"; FAIL=1; fi; }

# --- 1. next_smali_dir ---
mkdir -p "$T/dec/smali" "$T/dec/smali_classes2" "$T/dec/smali_classes3"
chk "$(next_smali_dir "$T/dec")" "$T/dec/smali_classes4" "next_smali_dir -> classes4"
mkdir -p "$T/dec2/smali"
chk "$(next_smali_dir "$T/dec2")" "$T/dec2/smali_classes2" "next_smali_dir -> classes2"

# --- 2. patch_unity_activity on .locals 1 ---
mkdir -p "$T/dec3"
cat > "$T/dec3/UnityPlayerActivity.smali" <<'EOF'
.class public Lcom/unity3d/player/UnityPlayerActivity;
.super Landroid/app/Activity;

.method public constructor <init>()V
    .locals 1

    invoke-direct {p0}, Landroid/app/Activity;-><init>()V

    return-void
.end method
EOF
patch_unity_activity "$T/dec3/UnityPlayerActivity.smali" >/dev/null
chk "$(grep -c 'invoke-static {}, Lcom/android/support/Main;->Start()V' "$T/dec3/UnityPlayerActivity.smali")" "1" "inject into .locals 1"
chk "$(grep -A1 '\.locals 1' "$T/dec3/UnityPlayerActivity.smali" | tail -1 | xargs)" "invoke-static {}, Lcom/android/support/Main;->Start()V" "inserts after .locals 1 line"

# idempotent
patch_unity_activity "$T/dec3/UnityPlayerActivity.smali" >/dev/null
chk "$(grep -c 'invoke-static {}, Lcom/android/support/Main;->Start()V' "$T/dec3/UnityPlayerActivity.smali")" "1" "idempotent injection"

# --- 3. patch_unity_activity on .locals 0 (original case) ---
cat > "$T/dec3/U0.smali" <<'EOF'
.method public constructor <init>()V
    .locals 0
    invoke-direct {p0}, Landroid/app/Activity;-><init>()V
.end method
EOF
patch_unity_activity "$T/dec3/U0.smali" >/dev/null
chk "$(grep -c 'Main;->Start' "$T/dec3/U0.smali")" "1" "inject into .locals 0"

# --- 4. missing .locals must FAIL ---
cat > "$T/dec3/UBad.smali" <<'EOF'
.method public constructor <init>()V
    invoke-direct {p0}, Landroid/app/Activity;-><init>()V
.end method
EOF
patch_unity_activity "$T/dec3/UBad.smali" >/dev/null 2>&1
chk "$?" "1" "no .locals -> explicit failure"

# --- 5. manifest ---
mkdir -p "$T/dec4"
cat > "$T/dec4/AndroidManifest.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.test.game">
    <application android:label="Game">
        <activity android:name="com.unity3d.player.UnityPlayerActivity"/>
    </application>
</manifest>
EOF
patch_manifest_launcher "$T/dec4/AndroidManifest.xml" >/dev/null
chk "$(grep -c 'com.android.support.Launcher' "$T/dec4/AndroidManifest.xml")" "1" "manifest service inserted"
chk "$(grep -c 'SYSTEM_ALERT_WINDOW' "$T/dec4/AndroidManifest.xml")" "1" "manifest permission inserted"
patch_manifest_launcher "$T/dec4/AndroidManifest.xml" >/dev/null
chk "$(grep -c 'com.android.support.Launcher' "$T/dec4/AndroidManifest.xml")" "1" "manifest idempotent"

# --- 6. MT inject (uses repo's MTDataFilesProvider/bin) ---
mkdir -p "$T/dec4/smali"
SYNC_MT=1
BUILD_TYPE=APK
REPO_DIR="$SELF_DIR"
DECODE_OUT="$T/dec4"
INJECT_MT_PROVIDER 2>&1 | sed 's/^/  mt: /'
chk "$(grep -c 'MTDataFilesProvider' "$T/dec4/AndroidManifest.xml")" "1" "manifest MT provider inserted"
chk "$(grep -c 'MTDataFilesWakeUpActivity' "$T/dec4/AndroidManifest.xml")" "1" "manifest MT activity inserted"
chk "$([ -f "$T/dec4/smali_classes2/bin/mt/file/content/MTDataFilesProvider.smali" ] && echo yes)" "yes" "MT smali copied to new dir"
chk "$(grep -c 'authorities="com.test.game.MTDataFilesProvider"' "$T/dec4/AndroidManifest.xml")" "1" "authorities uses package name"

echo "---- RESULT: FAIL=$FAIL ----"
exit $FAIL
