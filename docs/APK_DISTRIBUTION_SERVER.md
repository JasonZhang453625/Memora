# APK 国内下载源部署契约

App 的业务 API 已部署在 `https://api.memora.wang`，但 APK 下载源是独立的静态文件能力。发布流水线约定使用以下公网地址：

- `GET /downloads/android/latest.json`
- `GET /downloads/android/latest.apk`
- `GET /downloads/android/releases/v{version}/Memora-v{version}.apk`
- `GET /downloads/android/releases/v{version}/Memora-v{version}-arm64-v8a.apk`（可选，64 位设备优先下载）

`latest.json` 同时保存用户可见版本号和 Android 内部构建号。内部构建号固定按
`MAJOR * 10000 + MINOR * 100 + PATCH` 映射，例如 `2.1.8 -> 20108`；
`MINOR` 和 `PATCH` 必须位于 `0..99`。顶层字段保持向后兼容，同时支持可选扩展字段：
`abis`（按 ABI 映射精简包）、`minSupportedVersion`（低于该版本触发强制更新）、
`rolloutPercentage`（0..100 灰度比例，`0` 可用作紧急暂停开关）及 `signature`（Ed25519 规范化 JSON 签名）。

```json
{
  "schemaVersion": 1,
  "platform": "android",
  "channel": "stable",
  "version": "2.1.8",
  "versionCode": 20108,
  "publishedAt": "2026-08-08T00:00:00Z",
  "size": 85764455,
  "sha256": "...",
  "releaseNotes": ["新增应用内检查更新与安装"],
  "mandatory": false,
  "minSupportedVersion": "2.0.0",
  "rolloutPercentage": 100,
  "serverUrl": "https://api.memora.wang/downloads/android/releases/v2.1.8/Memora-v2.1.8.apk",
  "githubUrl": "https://github.com/JasonZhang453625/memora/releases/download/v2.1.8/app-release.apk",
  "abis": {
    "arm64-v8a": {
      "size": 46123456,
      "sha256": "...",
      "serverUrl": "https://api.memora.wang/downloads/android/releases/v2.1.8/Memora-v2.1.8-arm64-v8a.apk",
      "githubUrl": "https://github.com/JasonZhang453625/memora/releases/download/v2.1.8/app-arm64-v8a-release.apk"
    }
  }
}
```

## 服务器目录

生产机默认目录为 `/opt/memora-apk/android`：

```text
/opt/memora-apk/android/
├── app-release.apk
├── latest.apk
├── latest.json
└── releases/
    └── v2.1.6/
        └── Memora-v2.1.6.apk
```

`latest.apk` 与兼容旧链接的 `app-release.apk` 都指向当前正式版本；版本目录中的 APK 不覆盖、不原地修改。每次 `activate` 成功后，脚本默认仅在服务器保留最近 2 个版本目录（可通过 `MEMORA_APK_KEEP_RELEASES` 调整）并自动删除更早的旧版本，以节省磁盘空间；全部历史签名包长期保留在 GitHub Releases。

## 发布用户

创建非 root 的受限用户，例如 `memora-deploy`，并完成以下配置：

1. 将脚本安装为服务器命令：

   ```bash
   sudo install -D -m 0755 -o root -g root \
     deploy/memora-publish-apk /usr/local/libexec/memora-publish-apk
   ```
   上线脚本前先运行 `bash deploy/test-publisher.sh`。部署身份只读取和执行脚本。发布时会比对服务器和仓库脚本的 SHA-256，版本不同就停止，管理员核对后再安装。
2. 授予发布用户 `/opt/memora-apk/android` 和其暂存目录的写入权限。
3. 确保服务器安装 `bash`、`jq`、`sha256sum`、`stat`、`rsync` 和 `flock`。
4. 只给该用户写入 APK 目录所需的权限，不授予应用数据库、环境变量或业务日志权限。
5. 将发布 SSH 公钥加入该用户的 `authorized_keys`。

`prepare` 首次运行时从最新 APK 复制独立文件作为差量传输的基础。重试保留之前的进度。`verify` 和 `activate` 分别校验完整文件，激活时加锁并拒绝回退。以下命令仅展示接口。

```bash
/usr/local/libexec/memora-publish-apk prepare 2.1.6
/usr/local/libexec/memora-publish-apk verify 2.1.6 SHA256 SIZE
/usr/local/libexec/memora-publish-apk activate 2.1.6 SHA256 SIZE
```

GitHub Release 发布前只执行 `prepare` 和 `verify`。GitHub Release 成功公开后才执行 `activate`，因此失败的上传不会替换当前下载版本。

## Caddy 静态路由

在现有 `api.memora.wang` 站点中，把静态下载路由放在 API 反向代理之前：

```caddyfile
handle_path /downloads/* {
    # 宿主机 /opt/memora-apk 挂载到 Caddy 容器 /srv/downloads
    root * /srv/downloads
    header Access-Control-Allow-Origin "*"
    header X-Content-Type-Options "nosniff"
    file_server
}

handle {
    reverse_proxy 127.0.0.1:YOUR_API_PORT
}
```

服务器需要让 `.apk` 返回 `application/vnd.android.package-archive`，允许 Range 请求，并确保 `latest.json` 不被长期缓存。版本化 APK 可以使用长期不可变缓存。

## GitHub Environment

在 App 仓库创建 `production-download` Environment，并配置：

- `KEYSTORE_B64`
- `KEY_PROPERTIES_B64`
- `APK_DEPLOY_HOST`
- `APK_DEPLOY_PORT`
- `APK_DEPLOY_USER`
- `APK_DEPLOY_SSH_KEY`
- `APK_DEPLOY_KNOWN_HOSTS`

`APK_DEPLOY_KNOWN_HOSTS` 必须保存已经人工核验的服务器 Host Key；发布流水线不会关闭 SSH Host Key 校验。

## 验收

```bash
curl -fsS https://api.memora.wang/downloads/android/latest.json | jq .
curl -I https://api.memora.wang/downloads/android/latest.apk
curl -I https://api.memora.wang/downloads/android/app-release.apk
curl -I https://api.memora.wang/downloads/android/releases/v2.1.6/Memora-v2.1.6.apk
```

manifest 必须返回 `Access-Control-Allow-Origin: *`，三个 APK 地址必须支持 Range 请求。全部正常后，服务器端 APK 下载任务才算完成。仅 `/health` 返回 200 代表业务 API 在线，不代表下载源已部署。
