#!/usr/bin/env bash
# ============================================================
# AzurLane JMBQ 构建脚本（可自行维护版）
#
# 用法:  ./merge_build.sh <GAME_SERVER> [APK_URL]
#   GAME_SERVER : Bilibili / Xiaomi / ... 等渠道服，或 TW / EN / JP / KR
#   APK_URL     : 仅 APK 模式需要；XAPK 模式(TW/EN/JP/KR)用 apkeep 自动下载
#
# 环境变量:
#   MOD_URL          MOD 补丁 zip/rar 直链（默认取 MOD_REPO 的最新 Release）
#   MOD_VERSION      手动指定 MOD 版本号（配合 MOD_URL，默认 custom）
#   MOD_REPO         默认 JMBQ01/azurlan
#   APKTOOL_VERSION  默认 2.12.1
#   SYNC_MT          默认 1（注入 MTDataFilesProvider）；0 关闭
#   SPLIT_SIZE       7z 分卷大小，默认 800M
# ============================================================
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_DIR}"
GAME_SERVER="${1:-}"
APK_URL="${2:-}"
MOD_URL="${MOD_URL:-}"
MOD_VERSION="${MOD_VERSION:-}"
MOD_REPO="${MOD_REPO:-JMBQ01/azurlan}"
APKTOOL_VERSION="${APKTOOL_VERSION:-2.12.1}"
SYNC_MT="${SYNC_MT:-1}"
SPLIT_SIZE="${SPLIT_SIZE:-800M}"

# GitHub API 请求头：有 GH_TOKEN 时带上，避免匿名 60 次/小时限流
GH_AUTH=()
[ -n "${GH_TOKEN:-}" ] && GH_AUTH=(-H "Authorization: Bearer ${GH_TOKEN}")

BUILD_TYPE="APK"
DECODE_OUT="$WORK_DIR/DECODE_Output"
BUILD_TOOLS_DIR=""
AAPT_PATH=""
GAME_BUNDLE_ID=""
GAME_VERSION=""
PACKAGE_NAME=""
MOD_MENU_DIR="$WORK_DIR/JMBQ"

emit_env() { [ -n "${GITHUB_ENV:-}" ] && echo "$1" >> "$GITHUB_ENV" || true; }

die() { echo "错误: $*"; exit 1; }

# ---------- 1. 参数检查 ----------
CHECK_PARAM() {
    [ -z "${GAME_SERVER}" ] && die "服务器名称不能为空"
    echo "${GAME_SERVER}" | grep -q "^[a-zA-Z0-9]*$" || die "服务器参数只能包含英文字母和数字"

    case "${GAME_SERVER}" in
        "TW"|"EN"|"JP"|"KR")
            BUILD_TYPE="XAPK"
            echo "构建模式: XAPK (${GAME_SERVER})"
            ;;
        *)
            [ -z "${APK_URL}" ] && die "APK下载链接不能为空"
            BUILD_TYPE="APK"
            echo "构建模式: APK (${GAME_SERVER})"
            ;;
    esac
}

# ---------- 2. 包名表（XAPK 模式） ----------
SET_BUNDLE_ID() {
    case "$GAME_SERVER" in
        "TW") GAME_BUNDLE_ID="com.hkmanjuu.azurlane.gp" ;;
        "EN") GAME_BUNDLE_ID="com.YoStarEN.AzurLane" ;;
        "JP") GAME_BUNDLE_ID="com.YoStarJP.AzurLane" ;;
        "KR") GAME_BUNDLE_ID="kr.txwy.and.blhx" ;;
    esac
    [ -n "${GAME_BUNDLE_ID}" ] || die "无法为 ${GAME_SERVER} 确定包名"
    echo "包名: ${GAME_BUNDLE_ID}"
}

# ---------- 3. 工具下载 ----------
DOWNLOAD_APKEEP() {
    echo "正在下载 apkeep..."
    local api="https://api.github.com/repos/EFForg/apkeep/releases/tags/1.0.0"
    local link
    link=$(curl -fsSL ${GH_AUTH[@]+"${GH_AUTH[@]}"} "$api" | jq -r '.assets[] | select(.name | contains("x86_64-unknown-linux-gnu")) | .browser_download_url' | head -n 1)
    [ -n "${link}" ] && [ "${link}" != "null" ] || die "找不到 apkeep 下载链接"
    curl -fsSL -o "$WORK_DIR/apkeep" "$link" || die "apkeep 下载失败"
    chmod +x "$WORK_DIR/apkeep"
    echo "apkeep 就绪"
}

DOWNLOAD_APKTOOL() {
    echo "正在下载 apktool ${APKTOOL_VERSION}..."
    local url="https://github.com/iBotPeaches/Apktool/releases/download/v${APKTOOL_VERSION}/apktool_${APKTOOL_VERSION}.jar"
    curl -fsSL -o "$WORK_DIR/apktool.jar" "$url" || die "apktool 下载失败: ${url}"
    [ -s "$WORK_DIR/apktool.jar" ] || die "apktool.jar 为空"
    echo "apktool 就绪"
}

# 下载 MOD 补丁（默认取 MOD_REPO 的最新 Release，可被 MOD_URL 覆盖）
DOWNLOAD_MOD_MENU() {
    echo "正在获取 MOD 补丁..."
    if [ -z "${MOD_URL}" ]; then
        local api="https://api.github.com/repos/${MOD_REPO}/releases/latest"
        local resp
        resp=$(curl -fsSL ${GH_AUTH[@]+"${GH_AUTH[@]}"} "$api") || die "获取 MOD Release 失败"
        MOD_VERSION=$(echo "$resp" | jq -r '.tag_name // empty')
        MOD_URL=$(echo "$resp" | jq -r '[.assets[] | select((.name|endswith(".rar")) or (.name|endswith(".zip")))][0].browser_download_url // empty')
    fi
    [ -n "${MOD_URL}" ] || die "找不到 MOD 补丁下载链接"
    MOD_VERSION="${MOD_VERSION:-custom}"

    local ext="${MOD_URL##*.}"
    case "$ext" in zip|rar) ;; *) ext="zip" ;; esac
    local patch="$WORK_DIR/MOD_MENU.${ext}"
    curl -fsSL -o "$patch" "$MOD_URL" || die "MOD 补丁下载失败: ${MOD_URL}"

    command -v 7z >/dev/null 2>&1 || die "未找到 7z，请先安装 p7zip-full"
    rm -rf "$MOD_MENU_DIR"
    mkdir -p "$MOD_MENU_DIR"
    7z x -y "$patch" -o"$MOD_MENU_DIR" >/dev/null || die "解压 ${patch} 失败"
    echo "MOD 版本: ${MOD_VERSION}"
    ls -la "$MOD_MENU_DIR" 2>/dev/null || true
    emit_env "JMBQ_VERSION=${MOD_VERSION}"
}

# ---------- 4. 下载游戏包 ----------
DOWNLOAD_APK() {
    if [ "${BUILD_TYPE}" = "XAPK" ]; then
        echo "正在使用 apkeep 下载 XAPK..."
        rm -f "$WORK_DIR/${GAME_BUNDLE_ID}.xapk"
        "$WORK_DIR/apkeep" -a "${GAME_BUNDLE_ID}" "$WORK_DIR/" || die "XAPK 下载失败"
        [ -f "$WORK_DIR/${GAME_BUNDLE_ID}.xapk" ] || die "未找到 ${GAME_BUNDLE_ID}.xapk"
        echo "正在从 XAPK 中提取文件..."
        rm -rf "$WORK_DIR/${GAME_BUNDLE_ID}"
        unzip -o "$WORK_DIR/${GAME_BUNDLE_ID}.xapk" -d "$WORK_DIR/${GAME_BUNDLE_ID}" >/dev/null || die "XAPK 解压失败"
        [ -f "$WORK_DIR/${GAME_BUNDLE_ID}/${GAME_BUNDLE_ID}.apk" ] || die "XAPK 内未找到 ${GAME_BUNDLE_ID}.apk"
        mv "$WORK_DIR/${GAME_BUNDLE_ID}/${GAME_BUNDLE_ID}.apk" "$WORK_DIR/${GAME_BUNDLE_ID}.apk"
    else
        echo "正在下载 APK..."
        curl -fsSL -o "$WORK_DIR/${GAME_SERVER}.apk" "$APK_URL" || die "APK 下载失败: ${APK_URL}"
        echo "APK 下载完成"
    fi
}

DELETE_ORGINAL_XAPK() {
    [ "${BUILD_TYPE}" = "XAPK" ] && rm -f "$WORK_DIR/${GAME_BUNDLE_ID}.xapk"
    return 0
}

VERIFY_APK() {
    local apk="$1"
    echo "正在验证: ${apk}"
    [ -f "${apk}" ] || die "APK 文件未找到: ${apk}"
    local size
    size=$(wc -c < "${apk}")
    [ "${size}" -ge 1024 ] || die "APK 文件大小异常 (${size})"
    unzip -t "${apk}" >/dev/null 2>&1 || die "APK 文件损坏"
    echo "APK 验证通过 (${size} bytes)"
}

# ---------- 5. 反编译 ----------
DECODE_APK() {
    local apk="$1"
    echo "正在反编译: ${apk}"
    rm -rf "$DECODE_OUT"
    java -jar "$WORK_DIR/apktool.jar" d -f "$apk" -o "$DECODE_OUT" || die "APK 反编译失败"
    echo "反编译完成"
}

DELETE_ORGINAL_APK() {
    local apk="$1"
    rm -f "$apk"
    return 0
}

# ---------- 6. 计算下一个 smali_classes 目录 ----------
# 已存在 smali(smali_classes1/2/3...) 时，返回一个不冲突的 smali_classes<N> 路径
next_smali_dir() {
    local target="$1"
    local max=1
    local d n
    for d in "$target"/smali_classes*; do
        [ -d "$d" ] || continue
        n="${d##*smali_classes}"
        case "$n" in ''|*[!0-9]*) continue ;; esac
        [ "$n" -gt "$max" ] && max="$n"
    done
    echo "$target/smali_classes$((max + 1))"
}

# ---------- 7. 注入 Main->Start()V ----------
# 在 UnityPlayerActivity.<init>()V 的 ".locals N" 之后插入 invoke-static。
# 不再硬编码 .locals 0；未找到 .locals 或构造函数时直接报错（不再静默失败）。
patch_unity_activity() {
    local smali_file="$1"
    [ -f "$smali_file" ] || { echo "找不到 ${smali_file}"; return 1; }
    if grep -q 'Lcom/android/support/Main;->Start()V' "$smali_file"; then
        echo "  [skip] 已注入 Main->Start()V"
        return 0
    fi
    local tmp="${smali_file}.patchtmp"
    awk '
        BEGIN { inctor = 0; done = 0 }
        /^\.method public constructor <init>\(\)V[[:space:]]*$/ { inctor = 1 }
        inctor && !done && /^[[:space:]]*\.locals[[:space:]]+[0-9]+/ {
            print $0
            print "    invoke-static {}, Lcom/android/support/Main;->Start()V"
            done = 1
            next
        }
        inctor && /^\.end method/ {
            if (!done) { print "PATCH_ERROR: constructor has no .locals directive" > "/dev/stderr"; exit 1 }
            inctor = 0
        }
        { print }
    ' "$smali_file" > "$tmp" || { rm -f "$tmp"; echo "  [fail] 注入失败"; return 1; }
    grep -q 'invoke-static {}, Lcom/android/support/Main;->Start()V' "$tmp" || { rm -f "$tmp"; echo "  [fail] 注入校验失败"; return 1; }
    mv "$tmp" "$smali_file" || { rm -f "$tmp"; return 1; }
    echo "  [ok] 已注入 Main->Start()V"
    return 0
}

# ---------- 8. Manifest: Launcher service + 悬浮窗权限 ----------
patch_manifest_launcher() {
    local m="$1"
    [ -f "$m" ] || { echo "找不到 ${m}"; return 1; }
    grep -q '</application>' "$m" || { echo "manifest 缺少 </application>"; return 1; }

    if ! grep -q 'com.android.support.Launcher' "$m"; then
        sed -i 's#</application>#    <service android:name="com.android.support.Launcher" android:enabled="true" android:exported="false" android:stopWithTask="true"/>\n</application>#' "$m" || return 1
        echo "  [ok] Launcher service 已添加"
    else
        echo "  [skip] Launcher service 已存在"
    fi

    if ! grep -q 'SYSTEM_ALERT_WINDOW' "$m"; then
        sed -i 's#<application#<uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW"/>\n    <application#' "$m" || return 1
        echo "  [ok] SYSTEM_ALERT_WINDOW 权限已添加"
    else
        echo "  [skip] SYSTEM_ALERT_WINDOW 权限已存在"
    fi
    return 0
}

# ---------- 9. 合入 MOD ----------
PATCH_APK() {
    echo "正在合入 MOD..."
    local mod="$MOD_MENU_DIR"
    [ -d "$mod" ] || die "MOD 目录不存在: ${mod}"

    # 9.1 assets 覆盖
    if [ -d "$mod/assets" ]; then
        mkdir -p "$DECODE_OUT/assets"
        cp -r "$mod/assets/." "$DECODE_OUT/assets/" || die "复制 assets 失败"
        echo "  [ok] assets 已合入"
    fi
    if [ -d "$mod/lib" ]; then
        cp -r "$mod/lib" "$DECODE_OUT/" || die "复制 lib 失败"
        echo "  [ok] lib 已合入"
    fi

    # 9.2 smali_classes* 全部拷入新的 smali_classes<N>，避免序号冲突
    local copied=0 d dest
    for d in "$mod"/smali_classes*; do
        [ -d "$d" ] || continue
        dest=$(next_smali_dir "$DECODE_OUT")
        cp -r "$d" "$dest" || die "复制 smali 失败: ${d}"
        echo "  [ok] $(basename "$d") -> $(basename "$dest")"
        copied=$((copied + 1))
    done
    [ "${copied}" -gt 0 ] || die "MOD 中未找到 smali_classes* 目录"

    # 9.3 UnityPlayerActivity 注入
    local unity
    unity=$(find "$DECODE_OUT" -type f -name 'UnityPlayerActivity.smali' | head -n 1)
    [ -n "${unity}" ] || die "未找到 UnityPlayerActivity.smali"
    echo "UnityPlayerActivity: ${unity}"
    patch_unity_activity "$unity" || die "UnityPlayerActivity 注入失败"

    # 9.4 Manifest
    patch_manifest_launcher "$DECODE_OUT/AndroidManifest.xml" || die "Manifest 修改失败"
    echo "MOD 合入完成"
}

# ---------- 10. 注入 MT 文件提供器 ----------
INJECT_MT_PROVIDER() {
    if [ "${SYNC_MT}" != "1" ]; then
        echo "已关闭 MT 文件提供器注入 (SYNC_MT=${SYNC_MT})"
        return 0
    fi
    echo "正在注入 MTDataFilesProvider..."
    local m="$DECODE_OUT/AndroidManifest.xml"
    local src="$REPO_DIR/MTDataFilesProvider/bin"
    [ -f "$m" ] || die "找不到 ${m}"
    [ -d "$src" ] || die "找不到 ${src}"

    local pkg=""
    if [ "${BUILD_TYPE}" = "XAPK" ]; then
        pkg="${GAME_BUNDLE_ID}"
    else
        pkg=$(grep -oP 'package="\K[^"]+' "$m" || true)
    fi
    [ -n "${pkg}" ] || { echo "无法识别包名，跳过 MT 注入"; return 0; }
    echo "目标包名: ${pkg}"

    if grep -q 'MTDataFilesProvider' "$m"; then
        echo "  [skip] MT 组件已存在"
        return 0
    fi

    local dest
    dest=$(next_smali_dir "$DECODE_OUT")
    mkdir -p "$dest"
    cp -r "$src" "$dest/bin" || die "复制 MT smali 失败"
    echo "  [ok] MT smali -> $(basename "$dest")/bin"

    local prov='<provider android:name="bin.mt.file.content.MTDataFilesProvider" android:authorities="'"${pkg}"'.MTDataFilesProvider" android:exported="true" android:grantUriPermissions="true" android:permission="android.permission.MANAGE_DOCUMENTS"><intent-filter><action android:name="android.content.action.DOCUMENTS_PROVIDER"/></intent-filter></provider>'
    local act='<activity android:name="bin.mt.file.content.MTDataFilesWakeUpActivity" android:exported="true" android:excludeFromRecents="true" android:theme="@android:style/Theme.Translucent.NoTitleBar"/>'
    sed -i "s#</application>#${prov}${act}</application>#" "$m" || die "Manifest 注入 MT 失败"
    grep -q 'MTDataFilesProvider' "$m" || die "MT 注入校验失败"
    echo "  [ok] MT 文件提供器注入完成"
}

# ---------- 11. 打包 ----------
BUILD_APK() {
    local out="$1"
    echo "正在打包: ${out}"
    rm -f "$out"
    java -jar "$WORK_DIR/apktool.jar" b -f "$DECODE_OUT" -o "$out" || die "APK 构建失败"
    echo "APK 构建成功"
}

# ---------- 12. 对齐 + 签名 ----------
OPTIMIZE_AND_SIGN_APK() {
    local input="$1"
    local final="$input"
    local unsigned="${input%.apk}.unsigned.apk"
    local work="$WORK_DIR"
    local keydir="$REPO_DIR/key/"
    local privkey="${keydir}testkey.pk8"
    local cert="${keydir}testkey.x509.pem"

    [ -f "$input" ] || die "找不到输入 APK: ${input}"
    [ -f "$privkey" ] && [ -f "$cert" ] || die "找不到签名密钥: ${privkey} / ${cert}"

    export PATH="${PATH}:${BUILD_TOOLS_DIR}"
    command -v zipalign >/dev/null 2>&1 || die "未找到 zipalign (${BUILD_TOOLS_DIR})"
    command -v apksigner >/dev/null 2>&1 || die "未找到 apksigner (${BUILD_TOOLS_DIR})"

    echo "正在对齐..."
    zipalign -f 4 "$input" "$unsigned" || die "zipalign 失败"
    rm -f "$input"

    echo "正在签名..."
    apksigner sign --key "$privkey" --cert "$cert" "$unsigned" || { rm -f "$unsigned"; die "apksigner 失败"; }
    apksigner verify --print-certs "$unsigned" >/dev/null 2>&1 || { rm -f "$unsigned"; die "签名校验失败"; }
    mv "$unsigned" "$final"
    echo "签名完成"
}

# ---------- 13. 版本号 ----------
GET_GAME_VERSION() {
    local apk="$1"
    [ -f "$apk" ] || die "APK 文件不存在: ${apk}"
    if [ -x "$AAPT_PATH" ]; then
        GAME_VERSION=$("$AAPT_PATH" dump badging "$apk" | grep -m1 "versionName" | sed "s/.*versionName='\([^']*\)'.*/\1/")
    fi
    [ -n "${GAME_VERSION}" ] || die "无法从 APK 提取版本号"
    echo "游戏版本: ${GAME_VERSION}"
    emit_env "VERSION=${GAME_VERSION}"
}

# ---------- 14. 重命名（APK 模式） ----------
RENAME_APK() {
    local apk="$1"
    [ -f "$apk" ] || return 0
    PACKAGE_NAME=$("$AAPT_PATH" dump badging "$apk" | grep -m1 "^package: name=" | sed "s/.*name='\([^']*\)'.*/\1/")
    [ -n "${PACKAGE_NAME}" ] || die "无法从 APK 提取包名"
    mv "$apk" "$WORK_DIR/${PACKAGE_NAME}.apk" || die "重命名失败"
    echo "重命名 -> ${PACKAGE_NAME}.apk"
}

# ---------- 15. 重打 XAPK ----------
REPACK_XAPK() {
    [ "${BUILD_TYPE}" = "XAPK" ] || return 0
    echo "正在重新打包 XAPK..."
    local dir="$WORK_DIR/${GAME_BUNDLE_ID}"
    local out="$WORK_DIR/${GAME_BUNDLE_ID}.xapk"
    mkdir -p "$dir"
    mv -f "$WORK_DIR/${GAME_BUNDLE_ID}.apk" "$dir/${GAME_BUNDLE_ID}.apk" || die "移动 APK 到 XAPK 目录失败"
    ( cd "$dir" && zip -qr "$out" . ) || die "XAPK zip 失败"
    echo "XAPK 重打包完成"
}

# ---------- 16. 7z 分卷 ----------
CREATE_SPLIT_ARCHIVES() {
    local final
    if [ "${BUILD_TYPE}" = "XAPK" ]; then
        final="$WORK_DIR/${GAME_BUNDLE_ID}.xapk"
    elif [ -f "$WORK_DIR/${PACKAGE_NAME}.apk" ]; then
        final="$WORK_DIR/${PACKAGE_NAME}.apk"
    else
        final="$WORK_DIR/${GAME_SERVER}.apk"
    fi
    [ -f "$final" ] || die "最终文件未找到: ${final}"
    command -v 7z >/dev/null 2>&1 || die "未找到 7z，请安装 p7zip-full"

    local name="${GAME_SERVER}-V.${GAME_VERSION}.7z"
    echo "正在压缩: ${final}"
    rm -f "$WORK_DIR/${name}".0*
    7z a "-v${SPLIT_SIZE}" "$WORK_DIR/${name}" "$final" >/dev/null || die "7z 压缩失败"
    ls -lh "$WORK_DIR/${name}".0* 2>/dev/null || true
    echo "分卷完成: ${name}.001 ..."
}

PRINT_LOGO() {
    cat <<'EOF'
    ____  _____  ______    __      __
   /  _/ /  _/  / ____/   / /     / /
   / /   / /   / __/     / /     / /
  _/ /  _/ /  / /___    / /___  / /___
 /___/ /___/ /_____/   /_____/ /_____/
EOF
}

main() {
    PRINT_LOGO
    CHECK_PARAM

    if ! command -v java >/dev/null 2>&1; then
        die "未找到 java，请先安装 JDK 17/18"
    fi
    local tools_root="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
    BUILD_TOOLS_DIR=$(find "$tools_root/build-tools" -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1)
    AAPT_PATH="${BUILD_TOOLS_DIR}/aapt"
    [ -n "${BUILD_TOOLS_DIR}" ] && [ -x "${AAPT_PATH}" ] || die "找不到 Android build-tools (检查 ANDROID_HOME=${tools_root})"

    if [ "${BUILD_TYPE}" = "XAPK" ]; then
        SET_BUNDLE_ID
        DOWNLOAD_APKEEP
        DOWNLOAD_APKTOOL
        DOWNLOAD_MOD_MENU
        DOWNLOAD_APK
        DELETE_ORGINAL_XAPK
        VERIFY_APK "$WORK_DIR/${GAME_BUNDLE_ID}.apk"
        DECODE_APK "$WORK_DIR/${GAME_BUNDLE_ID}.apk"
        DELETE_ORGINAL_APK "$WORK_DIR/${GAME_BUNDLE_ID}.apk"
        PATCH_APK
        INJECT_MT_PROVIDER
        BUILD_APK "$WORK_DIR/${GAME_BUNDLE_ID}.apk"
        OPTIMIZE_AND_SIGN_APK "$WORK_DIR/${GAME_BUNDLE_ID}.apk"
        GET_GAME_VERSION "$WORK_DIR/${GAME_BUNDLE_ID}.apk"
        REPACK_XAPK
    else
        DOWNLOAD_APKTOOL
        DOWNLOAD_MOD_MENU
        DOWNLOAD_APK
        VERIFY_APK "$WORK_DIR/${GAME_SERVER}.apk"
        DECODE_APK "$WORK_DIR/${GAME_SERVER}.apk"
        DELETE_ORGINAL_APK "$WORK_DIR/${GAME_SERVER}.apk"
        PATCH_APK
        INJECT_MT_PROVIDER
        BUILD_APK "$WORK_DIR/${GAME_SERVER}.apk"
        OPTIMIZE_AND_SIGN_APK "$WORK_DIR/${GAME_SERVER}.apk"
        GET_GAME_VERSION "$WORK_DIR/${GAME_SERVER}.apk"
        RENAME_APK "$WORK_DIR/${GAME_SERVER}.apk"
    fi

    CREATE_SPLIT_ARCHIVES
    echo "构建完成！类型: ${BUILD_TYPE}，版本: ${GAME_VERSION}"
}

# 允许被 source 以复用/测试其中的函数
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main
fi
