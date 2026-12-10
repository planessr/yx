# 萤讯 · 自托管聊天系统

一套可以自己部署的即时通讯系统，功能对标 Telegram 的基础形态：注册登录、找人、一对一会话、消息实时收发、已读回执、在线状态。

**当前状态：可运行的最小可用版本（MVP 骨架），已经跑通全链路，不是纸面方案。**

- 服务端：Go 单文件，编译产物约 11 MB，静态链接，服务器上不需要装任何运行环境
- 客户端：Flutter，一套代码出 Android / Windows / iOS / 网页
- 存储：SQLite 单文件（WAL 模式），零配置，拷走就是备份

---

## 一、现在能做什么

| 能力 | 说明 |
| --- | --- |
| 注册 / 登录 | 用户名 + 密码，密码用 bcrypt 加盐存储，登录发 JWT 令牌（30 天有效） |
| 通讯录 | 按用户名或昵称搜索，点一下直接开聊 |
| 一对一会话 | 同一对用户只创建一个会话，不会重复 |
| 消息实时收发 | 长连接推送，对方发消息基本瞬时到达 |
| 历史消息 | 按时间倒序分页拉取，每页 30 条，滚动加载更多 |
| 已读回执 | 对方读到哪条，自己这边显示双勾 |
| 未读数 | 会话列表角标、底部导航总角标 |
| 在线状态 | 在线绿点、最近在线时间 |
| 正在输入 | 对方打字时顶部提示"正在输入…" |
| 多端同步 | 同一账号手机和电脑同时登录，任一端发消息，另一端实时出现 |
| 断线重连 | 网络抖动后指数退避重连，重连成功自动补拉会话和消息 |
| 发送幂等 | 每条消息带客户端唯一编号，重复提交不会产生两条 |
| 安卓后台常驻 | 前台服务持有长连接，退到后台、锁屏都不掉线 |
| 消息通知 | 在后台收到消息弹系统通知，点开直达对应会话 |

## 二、目录结构

```
.
├── server/                    服务端（Go）
│   ├── main.go                启动、路由、跨域
│   ├── auth.go                密码加密、令牌签发与校验
│   ├── store.go               数据库读写（SQLite）
│   ├── hub.go                 长连接管理、在线状态、消息分发
│   ├── api.go                 HTTP 接口
│   ├── cmd/smoketest/         后端端到端冒烟测试（20 项）
│   └── data/                  运行后自动生成，数据库和密钥都在这里
├── client/                    客户端（Flutter）
│   ├── lib/core/api_client.dart     HTTP 接口封装
│   ├── lib/core/realtime.dart       长连接 + 自动重连 + 心跳
│   ├── lib/core/transport.dart      实时通道的两种实现（原生 / Dart）
│   ├── lib/core/native_bridge.dart  与安卓原生服务通信的通道
│   ├── lib/core/app_state.dart      全局状态（会话、消息、在线）
│   ├── lib/pages/                   登录页、会话列表、聊天页、通讯录、我的、权限引导
│   ├── lib/models/models.dart       数据模型
│   ├── android/app/src/main/kotlin/com/yunxin/yunxin_client/
│   │   ├── ImForegroundService.kt   前台服务，持有唯一长连接
│   │   ├── ImNotifications.kt       通知渠道与消息通知
│   │   ├── ImBus.kt                 原生 → Flutter 的事件总线
│   │   ├── BootReceiver.kt          开机自启
│   │   └── MainActivity.kt          通道注册、权限申请、通知点击跳转
│   └── test/e2e_test.dart           客户端↔服务端联调测试（11 项）
├── screenshots/               实机截图
└── README.md
```

## 三、三分钟跑起来

### 1. 启动服务端

```bash
cd server
go build -o yunxin-server .
./yunxin-server
```

默认监听 `:8080`，数据库写在 `./data/yunxin.db`。启动后访问 `http://localhost:8080/healthz` 应返回 `{"status":"up"}`。

可用的环境变量：

```bash
ADDR=:9000                          # 监听地址
DB_PATH=/var/lib/yunxin/yunxin.db   # 数据库位置
JWT_SECRET=自己生成的长随机串         # 不设会自动生成并存到 data/.jwt_secret
```

### 2. 启动客户端

```bash
cd client
flutter pub get
flutter run -d windows      # Windows 桌面
flutter run -d chrome       # 浏览器里看效果
flutter run -d android      # 安卓真机或模拟器
```

登录页第三行填服务器地址：

- 电脑上跑客户端、电脑上跑服务端：`http://127.0.0.1:8080`
- 安卓模拟器连本机：`http://10.0.2.2:8080`
- 手机连同一个 Wi-Fi 下的电脑：`http://电脑局域网IP:8080`
- 已部署到服务器：`https://你的域名`（走 https 时长连接自动走 wss）

### 3. 体验

开两个客户端（或一台电脑 + 一个手机），注册两个账号，在通讯录里搜对方用户名，点进去发消息。

## 四、接口一览

所有业务接口都在 `/api/v1` 下，除注册登录外都要在请求头带 `Authorization: Bearer <令牌>`。

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| POST | /auth/register | 注册，返回令牌和用户信息 |
| POST | /auth/login | 登录 |
| GET | /me | 取当前用户 |
| GET | /users?q=关键词 | 搜索用户 |
| GET | /chats | 会话列表（含最后一条消息、未读数） |
| POST | /chats/direct | 建立或获取与某人的私聊，body `{"peer_id": 2}` |
| GET | /chats/{id}/messages?before_id=&limit= | 拉历史消息 |
| POST | /chats/{id}/messages | 发消息，body `{"client_msg_id","type","text","reply_to"}` |
| POST | /chats/{id}/read | 标记已读，body `{"message_id": 123}` |
| GET | /ws?token=令牌 | 长连接，实时事件通道 |

长连接推送的事件类型：`ready`（连接就绪）、`message.new`（新消息）、`read`（已读回执）、`presence`（上下线）、`typing`（正在输入）、`pong`（心跳回应）。

## 五、部署到你的服务器

推荐 Ubuntu 22.04 及以上。先交叉编译出 Linux 版本（在任意有 Go 的机器上）：

```bash
cd server
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -ldflags "-s -w" -o yunxin-linux-amd64 .
```

把 `yunxin-linux-amd64` 传到服务器：

```bash
sudo mkdir -p /opt/yunxin/data
sudo cp yunxin-linux-amd64 /opt/yunxin/yunxin-server
sudo chmod +x /opt/yunxin/yunxin-server
sudo chown -R www-data:www-data /opt/yunxin
```

写一个开机自启服务 `/etc/systemd/system/yunxin.service`：

```ini
[Unit]
Description=Yunxin IM Server
After=network.target

[Service]
Type=simple
User=www-data
WorkingDirectory=/opt/yunxin
ExecStart=/opt/yunxin/yunxin-server
Environment=ADDR=127.0.0.1:8080
Environment=DB_PATH=/opt/yunxin/data/yunxin.db
Environment=JWT_SECRET=换成你自己的长随机串
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now yunxin
sudo systemctl status yunxin
```

前面挂 Nginx，注意长连接必须带这两行 upgrade 头，否则实时消息会退化成收不到：

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_read_timeout 3600s;
}
```

配好 HTTPS 证书后，客户端里地址填 `https://你的域名`。

## 六、客户端打包

```bash
cd client

# 安卓安装包
flutter build apk --release
# 产物：build/app/outputs/flutter-apk/app-release.apk

# Windows 可执行目录（必须在 Windows 上执行）
flutter build windows --release
# 产物：build/windows/x64/runner/Release/
```

安卓和 Windows 的签名、图标、应用名，改 `client/android/app/build.gradle.kts` 和 `client/windows/runner/Runner.rc`。

## 七、安卓后台常驻与消息通知

安卓的进程管理比较激进，App 一退到后台就可能被回收。萤讯的做法是**把长连接从 Flutter 挪到原生前台服务**里，而不是让 Dart 侧硬扛。

- 登录成功后启动前台服务 `ImForegroundService`，由它持有唯一一条 WebSocket，界面关掉也照常运行
- 服务类型用 `specialUse`。**不能用 `dataSync`**——Android 15 起这类服务每天累计只能跑 6 小时，超时被系统强制停掉，做 IM 必踩这个坑
- 收到 `message.new` 时先看 App 在不在前台：在前台就交给界面刷新，在后台才弹系统通知
- 同一个会话复用同一个通知 id，后来的消息覆盖前一条，不会在通知栏堆一屏
- 点通知直接进对应聊天页，冷启动也能跳（原生侧先把会话号存着，等 Flutter 就绪再补发）
- 开机自启：`BootReceiver` 收到 `BOOT_COMPLETED` 后按上次的登录参数把服务拉起来
- 断线重连：1/2/3/5/8/13/20/30 秒指数退避，最多退到 30 秒一档

### 手机上要点的三步

App 内"我 → 后台消息与通知"会引导完成：

1. **允许发送通知** —— Android 13 起必须运行时申请，不给权限则消息照收但不提醒
2. **忽略电池优化** —— 不加白名单，熄屏一段时间后系统会冻结后台
3. **允许自启动** —— 国产 ROM 的开关，按钮会跳到对应机型设置页（小米、华为、OPPO、vivo、一加、三星、魅族都做了适配，找不到就退回应用详情页）

另外两件手动的事，对存活率影响很大：

- 最近任务界面把萤讯**往下拉锁定**，一键清理时不会被一起清掉
- 华为/荣耀：应用启动管理改成手动管理，自启动、关联启动、后台活动全开

### 只有一条连接

原生服务在跑时，Flutter 侧不再单独建连接，所以同一条消息不会弹两次通知。Windows、网页、iOS 仍用 Dart 侧长连接，不需要这些设置。

## 八、数据与备份

所有数据在一个 SQLite 文件里：`data/yunxin.db`。备份就是停服务拷文件，或者不停服务直接：

```bash
sqlite3 data/yunxin.db ".backup '/backup/yunxin-$(date +%F).db'"
```

## 九、已经验证到什么程度

- 后端冒烟测试 `go run ./cmd/smoketest`：注册、登录、错误密码拦截、建会话、实时收发、幂等去重、历史消息、已读回执、未读数、在线状态、越权拦截，共 20 项全部通过
- 服务端推送的新消息带发送者昵称（通知栏标题要用），已单独验证
- 客户端联调测试 `flutter test test/e2e_test.dart`：用客户端自己的网络代码打真实服务，覆盖注册、搜索、建会话、双向实时收发、历史、已读、会话列表、幂等、断线重连，11 项全部通过
- 安卓安装包真实编译通过（`flutter build apk`，compileSdk 36 / targetSdk 36 / minSdk 24），并核对了产物里的声明：8 个权限齐全、前台服务类型为 `specialUse`（0x40000000）、开机广播已注册、5 个原生类都已编入
- 界面：用真实浏览器驱动完成了登录、进会话、发消息、切换通讯录的完整操作，截图见 `screenshots/`

## 十、还没做的部分

文字消息之外的能力都还没有，这些是下一阶段的工作，不是遗漏：

图片/文件/语音消息、群聊、消息撤回与编辑、@提醒、表情与贴纸、朋友圈/动态、端到端加密、厂商离线推送、多端已读游标同步、管理后台。

通知这块目前的边界要说清楚：服务在，且系统没把进程清掉，消息一定到；如果用户手动强杀 App 或者 ROM 强制清理，本地通知就发不出来，那种场景需要接厂商推送通道（小米/华为/OPPO/vivo 的推送服务或 FCM），属于另一件事。具体评估见 `可行性评估.md`。
## 十一、签名与自动打包

仓库里带了一条工作流 `.github/workflows/android.yml`，推标签或者手动点一下就能出正式签名的安装包。

### 需要的四个 Secret

在仓库 Settings → Secrets and variables → Actions 里添加：

| Secret 名称 | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 签名文件 `yingxun-release.jks` 用 base64 编码后的整段文本 |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密码 |
| `ANDROID_KEY_ALIAS` | `yingxun` |
| `ANDROID_KEY_PASSWORD` | 密钥密码（与 keystore 密码相同） |

生成 base64 的命令（Windows 用 PowerShell 的 `[Convert]::ToBase64String`，Linux/macOS 用下面这条）：

```bash
base64 -w0 yingxun-release.jks > keystore.txt
```

### 触发方式

- 推 `v` 开头的标签，例如 `git tag v0.1.1 && git push origin v0.1.1`
- 或者在 Actions 页面点「Run workflow」手动跑，可以选是否创建 Release

产物会同时存到 Actions 的 Artifacts 和 Release 附件里，文件名形如 `萤讯-0.1.0-2e7eb37.apk`。

### 本地打包

把 `yingxun-release.jks` 放到 `client/android/app/`，把 `key.properties` 放到 `client/android/`，然后 `flutter build apk --release` 出来的就是正式签名的包。这两个文件都在 `.gitignore` 里，不会被提交。

**签名文件丢了就再也无法覆盖安装升级**，务必备份，并且不要提交到任何仓库。

---

## 十二、服务端部署（一键脚本）

服务器上执行：

```bash
curl -fsSL https://raw.githubusercontent.com/planessr/yx/main/install.sh -o install.sh
sudo bash install.sh
```

会出交互菜单，首次选「立即安装」，装好以后选「更新」即可升级。

也可以不带菜单直接执行：

```bash
sudo bash install.sh install     # 安装或更新
sudo bash install.sh status      # 查看状态
sudo bash install.sh uninstall   # 卸载
```

脚本默认值：安装到 `/opt/yingxun`，配置在 `/etc/yingxun/yingxun.env`，数据在 `/opt/yingxun/data`，服务名 `yingxun`，默认端口 `8080`（安装时可改）。

内置的保护：更新前备份旧程序，新版本起不来自动回滚；改端口后连不通自动还原；卸载时会单独询问是否删除聊天数据。

国内下载慢可以先设置镜像前缀：

```bash
export GH_PROXY=https://ghfast.top/
```

服务端二进制由 `.github/workflows/server.yml` 交叉编译（amd64 / arm64），和安卓包一起发布在同一个 Release 里。

## 十三、下载地址（固定不变）

| 文件 | 用途 |
|---|---|
| `yingxun.apk` | 安卓安装包 |
| `yingxun-server-linux-amd64` | 服务端（x86 服务器） |
| `yingxun-server-linux-arm64` | 服务端（ARM 服务器、树莓派等） |

统一前缀：`https://github.com/planessr/yx/releases/latest/download/`

每次构建都覆盖同一个「latest」版本，所以上面这些地址永远有效，不用管版本号。

## 十四、管理面板

服务端内置网页管理面板，部署时不用额外装东西：

```
http://服务器IP:端口/admin
```

**管理员不用单独配**：服务端第一次启动后，打开 App 注册的第一个账号自动成为管理员，密码就是你自己设的那个。之后直接用这个账号登录面板。

部署完成后建议立刻注册，避免被其他人抢先。设置多个管理员可以在面板里把任意账号「设为管理员」。

### 能做什么

- 用户列表、搜索、分页，看每人发了多少条消息
- 设置 / 取消管理员
- 封禁 / 解封，封禁后对方立刻掉线且无法登录
- 重置用户密码、删除账号（连消息一起清）
- 数据清理：按天数删旧消息、按用户删消息、压缩数据库
- 定时清理：设定每天几点、保留多少天，到点自动执行
- 清理记录，每次删了多少条、释放多少空间都有账

### 聊天记录查看

默认关闭。需要在「聊天记录」页手动打开开关才能看会话内容，也可以强制开启：

```bash
ADMIN_ALLOW_VIEW_MESSAGES=1
```

写进 env 文件后重启服务生效，此时页面开关不可关闭。

### 登录保护

密码连续错 5 次锁定 5 分钟；登录态 24 小时，操作时自动续期；管理接口和普通用户接口完全隔离。

## 十五、图片与视频消息

### 怎么发

聊天页输入框左边的「+」按钮打开菜单，选图片或视频。选完图片会再弹一次发送方式：

- **压缩发送**：长边压到 1600 像素、质量 82，日常看着没差别，体积小很多
- **原图**：按原始画质上传，点开能看到全部细节

压缩后如果体积反而变大，程序会自动改回发原图。

视频一期只做原文件上传，不做重新编码。

### 中转机制：服务器只是过路

图片和视频不在服务器长期存放，走的是"发出去—对方收下—自动销毁"：

1. 你选完文件先上传，服务器按临时中转存起来，只回一个编号
2. 对方打开聊天，客户端自动把文件拉到手机本地
3. 拉完立刻告诉服务器"收到了"，服务器开始倒计时删除
4. 倒计时走完（默认 5 分钟，留出断线重试的余地），文件从磁盘上真删掉，数据库里只留一条已删除记录

没人接收的文件不会一直堆着，默认 24 小时后自动清理。

两个时间都能改，写进 `yingxun.env` 重启生效：

```bash
MEDIA_GRACE_SECONDS=300   # 确认接收后保留多久（秒）
MEDIA_TTL_HOURS=24        # 一直没人领保留多久（小时）
MEDIA_SCAN_SECONDS=30     # 多久扫描一次
```

### 这个机制要付的代价

说清楚免得踩坑：

- **同一账号的第二台设备看不到历史图片**。文件在服务器上只活一份，第一台设备确认收到后就没了，另一台只能看到"文件已过期"
- **卸载重装或清除应用数据后，聊天记录里的图片视频全部失效**，因为本地那份也一起没了
- **服务器不承担长期存储**，本质是个会过期的大文件中转站

如果你希望聊天记录里的图片永久可回看，那就得改成长期存储（现在的老版本就是这么存的），两者不能兼得。

### 安全

下载走鉴权接口 `/api/v1/media/{编号}`，服务端会核对你是不是这个会话的成员，别人拿到编号也打不开（实测返回 403）。原来的 `/files/` 公开目录已经关掉，靠猜地址拿文件的路子没有了。

### 限制

| 类型 | 单个大小上限 | 支持格式 |
| --- | --- | --- |
| 图片 | 20 MB | jpg / jpeg / png / gif / webp / heic |
| 视频 | 200 MB | mp4 / mov / m4v / webm / 3gp |

视频最长 10 分钟。

### 本地留存

收到和发出的文件都存在应用私有目录 `media/` 下，按编号命名。App 重启会扫一遍这个目录，已经下过的不再重复请求，所以重启后图片照常能看。

### 备份提醒

图片视频是文件，不在数据库里。备份要连 `data/uploads` 一起拷——但注意，已经被清理掉的中转文件是拷不回来的，属于正常现象。

## 十六、语音通话

### 怎么用

在单聊页右上角点电话图标。对方那边会收到全屏来电（锁屏时用通知亮屏），点「接听」就开始通话。

通话界面提供三个操作：静音、免提、挂断。接通过后中间显示计时。

### 声音怎么走

声音不经过服务器，两端直连（点对点），服务器只负责把双方"介绍"给彼此，带宽和流量都不占你的服务器。这也是通话听起来延迟低的原因——延迟通常在几十毫秒，跨省也就一百多毫秒。

代价是有些网络环境下两端连不上，需要一台中转服兜底，见下面「打不通怎么办」。

### 已经处理的边界情况

- 对方忙线、不在线、拒接、超时未接（60 秒）都有明确提示
- 通话编号由服务器下发，第三方拿到编号也插不进别人的通话（实测被拦）
- 挂断后媒体通道立即释放，不会偷跑流量
- 对方 App 被系统杀掉后重新打开，如果这通电话还在响，来电会补推过来，不会白响一场
- 来电时点通知栏的「拒绝」，不用打开 App 就能回绝对方

### 跨城通话：中转服（安装时已自动配好）

两台手机不在同一个网里，能不能通取决于中间的网络愿不愿意让它们直接握手。国内不少宽带、公司的网络、手机流量都会挡掉这种直连，表现是一直卡在「正在接通」然后超时。

解决办法是让服务器当中转：声音还是端到端加密的，只是多绕一跳服务器。装好之后任何网络环境都能打通，不用你再操心。

**安装脚本会自动做这件事**，不需要手动敲命令。它会：

1. 装 coturn
2. 探测这台机器的公网 IP，写进中转配置
3. 随机生成一组专用账号密码
4. 放行 3478（TCP/UDP）和 49152-65535（UDP）
5. 把地址和密码写进 `/etc/yingxun/yingxun.env`，重启服务

装完能看到一行 `中转服已就绪：turn:你的IP:3478`。

**如果当时没配上**（比如没联网、没装 apt），在菜单里选第 7 项「配置通话中转」重跑一次即可。

**云服务器还要注意**：阿里云、腾讯云这类控制台有独立的安全组，必须手动放行这三个：

```
TCP 3478
UDP 3478
UDP 49152-65535
```

安全组不放行，服务器里配得再对，外面也连不进来。

### 家庭宽带 + Cloudflare Tunnel 的情况

很多人的服务端跑在家里的机器上，用 Cloudflare Tunnel 穿透出公网。这种架构下：

- **信令、消息、图片视频：完全没问题**。Tunnel 转发网页类流量，长连接和 WebSocket 都稳
- **语音中转：不行**。Tunnel 只转发 HTTP/HTTPS/WebSocket，语音中转要的是 UDP，穿不过去

所以这种情况下，语音只有两条路：

1. **靠直连（不花钱）**。声音是两台手机之间直接传，根本不经过你的服务器，也不经过 Cloudflare。只要两端网络允许直连，成都打北京和打隔壁没区别
2. **买一台带公网 IP 的小机器专门做中转**。一年几十块，1 核 1G、3M 带宽就够

要判断自己属于哪种，直接打一通试试就行：能听见对方说话就是直连成功，一直卡在「正在接通」就是被网络挡住了，需要第 2 条路。

### 只装中转的小机器怎么配

仓库里的 `turn.sh` 就是干这个的，在那台小机器上执行：

```bash
sudo bash turn.sh
```

它会装好 coturn、探测公网 IP、生成账号密码、放行端口，最后直接把要填的三行配置打印出来。把这三行加到家里服务端的 `/etc/yingxun/yingxun.env`，重启服务即可。

云厂商的安全组仍然要手动放行 `TCP 3478`、`UDP 3478`、`UDP 49152-65535`。

### 中转会不会很占带宽

不会。语音走 Opus 编码，一路通话大约 30～40 kbps，一小时也就 15MB 左右。1M 带宽的机器能同时扛二十几路，普通小机器完全够用。

### 客户端要不要重装

不用。连麦配置是每次发起通话时向服务器现拉的，服务器改完，手机上立刻生效。

### 换了服务器地址或密码

改 `/etc/yingxun/yingxun.env` 里的 `TURN_URL` / `TURN_USER` / `TURN_PASS`，重启服务即可。

### 当前不支持

- **视频通话**：留到下一版
- **群聊通话**：只有单聊能打
- **通话录音、通话记录列表**：都没做，服务器不留任何通话内容，也不记录谁给谁打过
- **同时多设备响铃**：同一账号只有当前活跃的那台会响
