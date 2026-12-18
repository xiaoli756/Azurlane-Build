# AzurLane JMBQ Build —— 自维护 Fork

这是 [`890769260/Azurlane-Build`](https://github.com/890769260/Azurlane-Build) 的可直接运行副本：
把原来的 `merge_build.sh` 加固了一轮，并给 GitHub Actions 加了 `mod_url` 等输入和 MOD 上游监控。

## 一、建 fork（二选一）

### 方式 A（推荐，最省事）：网页 Fork 后替换文件

1. 打开 <https://github.com/890769260/Azurlane-Build> → 右上角 **Fork** → **Create fork**。
   这样 `key/`、`MTDataFilesProvider/`、`images/` 等上游文件都会带过来。
2. 用本目录里的文件覆盖你 fork 里的同名文件：
   - `merge_build.sh`
   - `.github/workflows/build-apk.yml`、`build-xapk.yml`、`watch-mod.yml`
   - `RELEASE_NOTES.md`（可选）
3. 建议删除上游的两个旧工作流（`main.yml`、`xapk.yml`），避免 Actions 列表里出现两套重复入口。
4. 确认仓库里 `key/testkey.pk8`、`key/testkey.x509.pem` 存在（fork 自带）。

### 方式 B：把这个目录推成新仓库

1. 在 GitHub 新建空仓库（例如 `Azurlane-Build-fork`），不要勾选 README。
2. 本地推送：

```bash
cd Azurlane-Build-fork
git remote add origin https://github.com/<你的用户名>/Azurlane-Build-fork.git
git push -u origin main
```

3. **必须补签名密钥**：去上游的 <https://github.com/890769260/Azurlane-Build/tree/main/key> 下载
   `testkey.pk8`、`testkey.x509.pem`，放进你仓库的 `key/` 目录再 commit。
   没有它们，签名步骤会直接报错。

首次 `git push` 需要 GitHub 登录/Token；优先用浏览器走方式 A。

## 二、跑起来

### APK 模式（渠道服：Bilibili / Xiaomi / OPPO / vivo / Lenovo / JiuYou …）

Actions → **APK AzurLane JMBQ Build (self-maintained)** → Run workflow：

| 输入 | 说明 |
|---|---|
| `server_name` | 区服名称，纯英文/数字，例如 `Bilibili` |
| `download_url` | 官方 APK 直链（渠道服必须自己提供） |
| `mod_url` | 可选。留空 = 自动取 `JMBQ01/azurlan` 最新 Release |
| `mod_version` | 可选。留空 = 用 Release tag；手动填 `mod_url` 时建议同时填 |
| `apktool_version` | 默认 `2.12.1` |
| `skip_mt` | `1` = 不注入 MT 文件提供器 |

产出 Release：tag `<MOD版本>-APK`，资产 `<区服>-V.<游戏版本>.7z.001...`（800M 分卷）。

### XAPK 模式（TW / EN / JP / KR）

Actions → **XAPK AzurLane JMBQ Build (self-maintained)** → 选 `region`，apkeep 自动拉最新版。

产出 Release：tag `<MOD版本>-XAPK`。

### MOD 上游监控

`watch-mod.yml` 每天检查 `JMBQ01/azurlan` 最新 tag，比本仓库最新 Release 新就自动开 issue。

### 自动更新（auto-update.yml）

`auto-update.yml` 每天 00:45 UTC 检查 `JMBQ01/azurlan` 最新 Release：四个区服（TW/EN/JP/KR）在 `<MOD版本>-XAPK` 里缺哪个产物就自动 dispatch 哪个构建；渠道服 APK 需先在 `.github/apk-servers.json` 里填 `{"区服名": "官方APK直链"}`，缺哪个自动 dispatch 哪个。每周一 02:15 UTC 还会强制重建一次，用来跟上官方游戏版本更新。手动触发 **Auto update builds** 时，可填 `mod_tag` 指定 MOD 版本、填 `force=1` 强制重建。

## 三、相对上游的改动

| 项 | 上游 | 本副本 |
|---|---|---|
| UnityPlayerActivity 注入 | `sed` 硬编码 `.locals 0`，其他值静默失效 | `awk` 在任意 `.locals N` 下一行插入，找不到就报错 |
| smali 目录 | 新目录 = `smali_classes{MAX+1}` | 同左，且支持 MOD 里多个 `smali_classes*` |
| MT 文件提供器 | 固定 `smali_classes2` 或 `3` | 写入新序号目录，可用 `SYNC_MT=0` 关闭 |
| apktool | 默认 latest（TW 单独固定） | 统一固定，默认 2.12.1，可输入覆盖 |
| MOD 来源 | 仅 `JMBQ01/azurlan` 最新 Release | `mod_url` / `mod_version` 可指向任意镜像 |
| 签名 | 仅 sign | sign 后追加 `apksigner verify` |
| 自动化 | 手动 dispatch | `watch-mod.yml` 监控上游 MOD + `auto-update.yml` 自动补建/周期重建 |
| 自测 | 无 | `selftest.sh`（不依赖 Java） |

## 四、本地运行

需要：JDK 17/18、Android SDK + build-tools 35、`7z`（p7zip-full）、`zip`/`unzip`、`jq`、`curl`。

```bash
export ANDROID_HOME=/path/to/android-sdk
export PATH="$PATH:$ANDROID_HOME/build-tools/35.0.0"

./merge_build.sh Bilibili "https://example.com/azurlane-bilibili.apk"
./merge_build.sh EN
MOD_URL="https://example.com/MOD_MENU.zip" MOD_VERSION="3.4.0" ./merge_build.sh JP
bash selftest.sh   # 变换逻辑自测，14 项
```

## 五、注意

- 首次使用需卸载官方版（签名不同）。
- 韩服启动无响应、华为服卡顿是上游已知问题。
- `MOD_MENU` 由 `JMBQ01/azurlan` 提供，不属于本仓库。
