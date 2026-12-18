# 更新日志

## 2.1.50+178

听歌界面继续对齐 lx-music，并加入歌曲下载与音质选择。

- mini 播放条改为显示当前歌词；播放页把封面与歌词并排（封面左、歌词右），去掉底部歌词框，主内容上下铺满。
- 搜索支持“歌曲 / 歌单”类型和“全部平台”，搜索结果会显示来源；热门搜索词也会跟随当前类型搜索。歌单搜索结果可直接打开并播放。
- 播放页下一曲旁新增下载按钮；本地歌单和内置歌单详情支持批量下载，可选择全部、取消部分勾选或直接全部下载。
- 歌曲下载按队列执行，保存到下载目录的 `music` 文件夹；支持单曲和批量下载时选择 128K / 320K / 无损 / Hi-Res 音质，音源不支持时自动降级。
- 落雪音源导入会保存各平台声明的音质能力；播放页新增音质选择，切换音质保持当前位置和播放状态。

## 2.1.49+177

听歌模块深度移植 lx-music，直播解码纳入播放设置。

- 听歌页改为“搜索 / 歌单 / 排行 / 我的”四个入口；搜索页提供五个平台的热门搜索词；新增酷我、酷狗、QQ音乐、网易云、咪咕的内置推荐歌单和排行榜，支持封面、歌曲详情、播放全部及自动加载更多；网易云歌单按 trackIds 补齐完整歌曲。
- 新增咪咕平台搜索；QQ 音乐搜索改用官方落雪同款 PC 客户端签名接口，接口异常时回退旧搜索接口。
- 搜索结果和内置歌单统一补齐歌曲标识字段并注入 `meta`，改善各类落雪音源脚本的字段兼容性。
- 落雪音源宿主升级：兼容官方 `inited.sources` 对象、`lx.send` / `lx.on` 返回 Promise、`lx.request` 的 binary 响应、AES-ECB 无填充、RSA NoPadding 和官方默认请求头；`currentScriptInfo` 补充脚本原文。音源页新增“从链接导入”。
- 直播播放器改为与播放页共用同一套解码配置：`hwdec`、Android 兼容参数、60 帧补帧不再被直播播放忽略。

## 2.1.48+176

分组管理、更新取消、听歌与 60 帧补帧。

- 分组管理新增「调整分组」入口，紧挨「新建分组」；可勾选多个站源批量改到已有分组，或恢复按站源类型自动分组。
- 在线更新下载时按返回键或 Windows Esc 会先询问是否取消；确认后中止当前 HTTP 下载并清理未完成的临时升级包，不会继续尝试备用地址。
- 从糖果 APK 移植 60 帧补帧：设置 › 播放新增「60帧补帧」，通过 mpv 的帧插值 / display-resample 平滑到 60 帧；只在 mpv 内核生效，关闭时恢复音频同步。
- 移植糖果听歌模块：我的 › 听歌，支持 QQ音乐 / 酷狗 / 酷我 / 网易云平台搜索、落雪音乐（LX Music）自定义音源脚本导入、歌单、最近播放、播放页、歌词与封面；落雪音源在 Go 核心中通过 goja 执行。
- 移除「网盘与订阅」入口与内置网盘分享源，首页右上角的网盘分享快捷入口改为听歌入口；我的页对应入口改为「听歌」。
- 直播页新增搜索按钮，可按房间标题、主播名或房间号搜索；房间型源输入纯数字房间号时直接生成可播放的直达结果。

## 2.1.47+175

构建检查修复。

- 修复 `check_bundled_platforms.py`：构建机本地仓库即使还残留旧 `modules/guipian` 目录，也不会再因为「鬼片不应再内置」断言失败。
- `scripts/app_build.py` 增加退役内置模块过滤；鬼片目录即便还在，也不会被复制进 `native/core/bundled/` 打进安装包。检查改为核对实际会内置的模块清单，并继续要求 A123 内置。

## 2.1.46+174

备份修复、WebDAV 云同步与站源导入分组（开发快照，需各平台实机验证）。

- 修复导出备份时报「备份站源设置无效」：校验现在接受自定义 XBPQ / JS / PY 等带前缀的站源标识，关闭过脚本源后也能正常导出。
- 导出备份明确包含站源分组（`sourceLayout` 的命名、归属、排序与折叠状态）；恢复备份会一并还原分组，包括空分组，并重置 WebDAV 同步基线，避免旧墓碑影响恢复数据。
- 从 guoappxpx 移植 WebDAV 云同步：设置 › 存储 新增 WebDAV 配置与测试连接、自动同步（编辑防抖、播放进度定时、切后台补传）、立即双向合并、用本机 / 云端覆盖同步，以及局域网扫码填写配置。
- WebDAV 同步当前用户的追剧、追剧更新状态、观看记录和搜索历史；配置与密码只存本机，不进入普通备份。本地存储新增同步快照、墓碑 / 清除时间戳和变更通知。
- 添加 / 导入站源时可选分组：自定义 XBPQ 新增与导入、JS 沙箱导入、PY 沙箱导入、模块安装、TVBox 订阅导入都会在完成后询问分组；不选则继续按站源类型自动分组，也可当场新建分组。

## 2.1.45+173

内置站源调整、校验权限修复与入口统一（开发快照，需各平台实机验证）。

- 内置站源新增 A123 模块（`modules/a123`），并新增内置 PY 源「央视节目」（`assets/py/cctv.py`，首次启动播种到 PY 沙箱）；两者非限制级，默认可见。
- 移除鬼片源的内置：`modules/guipian` 不再随包打包；核心增加一次性迁移，升级时清理旧版已经装进数据目录的鬼片模块，用户之后自行重装不会再被清理。
- 「网盘分享」默认隐藏：App 端无手动开关记录时默认不出现在站源菜单 / 搜索里；本地服务版默认隐藏清单同步加入 `netdisk`，并递增显示列表版本以让老存档生效。
- 修复「分组优化」校验站源时，关闭了显示开关的站源被误报「当前用户没有此操作权限」：校验入口改为只校验用户权限、忽略显示开关；JS / PY 沙箱源同样绕过显示开关。
- 首页「全部站源」面板右上角的「管理站源」统一改名为「分组优化」，手机 / 平板 / 桌面 / 电视及 App 内入口保持一致。
- 分组优化、播放默认内核、缓冲圈、代理列表等本次改动继续保留。

## 2.1.44+172

分组优化、轻量动效与播放默认项调整（开发快照，需各平台实机验证）。

- 「我的」下「站源管理」更名为「分组优化」，页内标题、模块页入口提示同步更新。
- 站源校验发现失效源后，新增「一键移动到失效源」按钮，把校验失败的站源真正归入「已失效」分组；失败源会从临时「无效站源」区移出并保留无效标记。
- 分组管理新增「新建分组」按钮，不必先校验或修改某个站源即可创建空分组；空分组在分组管理和修改分组选择器中可见，分组优化页也会展示。
- 「已失效」分组新增批量卸载：勾选要处理的站源并二次确认后卸载模块 / XBPQ / JS / PY 源；内置站源与订阅源会提示到原管理入口处理，卸载后清理失效分组归属记录。
- 玻璃底栏关闭时自动进入轻量动效：页面转场仅保留短淡入，标签切换去掉位移，全局 `Motion` 时长压短，保留基本切换效果。
- Android 播放内核默认改为 mpv，ExoPlayer 保留为可手动选择的兼容内核。
- 播放缓冲圈直径缩至 Material 默认 36 的十分之一（3.6），并取消初始加载时「正在准备播放」文字的显示；切线路等临时提示仍然保留。
- 设置 › 代理 的站源代理列表现在合并内置源、小果模块与本地 XBPQ / JS / PY 沙箱源，所有已注册站源都能单独设置代理。

## 2.1.43+171

从 guoappxpx 移植功能，并保留 guoappxp 独有模块 / 入口（开发快照，需各平台实机验证）。

- 设置 › 关于 新增「检查更新」：读 GitHub Releases（wokaotianshi123/guoappxp），按当前平台与 ABI 挑安装包（安卓按 v7a / arm64 / x86_64，Windows 安装版下 setup、便携版下 zip），安装包下载默认走 `ghproxy.net` 加速、失败退回 GitHub 原链接，并用发布信息里的 sha256 判断同版本重新出包。
- 页面转场：子页面入栈改为淡入 + 微缩放 + 6% 共享轴位移（退栈反向），安卓侧滑返回手势保留；标签切换此前是硬切——`IndexedStack` 只绘制选中的那一页，套在上面的透明度动画看不到效果，现在换成同时绘制旧页与新页的交叉淡入 + 反向位移，动画结束仍回到 `IndexedStack`，离屏页的状态与滚动位置不变。
- 玻璃底栏接入：`shaders/dock_glass.frag` 的折射着色器此前只写了组件、从未被引用。底部导航现在默认用玻璃底栏（选中块滑动、鼠标悬停 / 按下时镜面抬起跟随，安卓按重力传感器倾斜反光），可在 设置 › 外观 › 玻璃底栏 关闭；电视端、系统「减少动画」与高对比度模式下自动退回普通 Material 底栏。
- 封面去重：同一部剧的同一张封面在发现页 / 搜索页 / 追剧页同时出现时，Dart 侧先合并成一次请求（引用计数，最后一个使用者放手才取消），不再每个 `CoverImage` 各发一次 IPC；取消不再被当成加载失败弹重试按钮。
- Go 核心懒编译：模块注册阶段只做语法检查（`parser.ParseFile`），`goja.Compile` 推迟到第一次起 VM 时执行并缓存。实测 13 个内置模块的注册成本从 119 ms 降到 42 ms（省 65%），启动时不再为「这次根本没被调用」的模块付编译时间。
- 备份入口从「设置 › 诊断」移到「设置 › 存储」，内容扩展为全量：模块包、JS / PY 脚本源、自定义 XBPQ、全部应用设置与窗口偏好都随单个 JSON 保存，恢复时直接装回模块与脚本；旧备份仍可恢复，已下载视频照旧保留。备份上限由 8 MiB 放宽到 16 MiB。
- 内置订阅与网络导入预设的加速前缀由 `cfkua.wokaotianshi.eu.org` 切换为 `ghproxy.net`。
- 站源模块（api:2）新增 `coverDecrypt` 能力：由脚本按封面地址返回解密规则（aes-cbc / aes-ecb / xor / text-xor，支持多规则回退），核心硬编码封面密钥保留为兜底（#348）。
- 搜索页新增按分类搜索：站源声明 `searchCategories` 后搜索框下方出现分类切换；核心、JS / PY 沙箱、模块脚本均支持 category 参数（向后兼容老脚本）（#350）。
- 桌面宽屏按视频比例调整窗口，退出恢复原尺寸，最大化 / 小窗时不调窗（#341）。
- 播放设置与设置页新增 0.05 步长倍速滑块（0.5~3 倍），离散快捷档保留。
- 按剧独立记忆的跳过片头片尾：区间设置 + 一键取当前进度 + 自动跳过，持久化到本机（#344，精简实现）。
- 修复跳过片头片尾在桌面端找不到入口：桌面播放页（`PlayerPage`）此前**完全没有播放设置入口**，倍速滑块、跳过片头片尾、弹幕样式只在手机竖屏播放页里。现在播放控制条多一个「播放设置」齿轮，弹出的就是同一套 `PlaybackSettings`（含按剧跳过区间与「一键取当前进度」）。
- 我的 › 播放 新增「跳过片头片尾」默认区间（片头 / 片尾秒数，0 表示不跳过）：没单独设置过的剧按它自动跳过；播放页里给某部剧单独设过就以那部剧为准，点「清除」也只对那部剧生效，不会又退回默认。默认值随备份一起导出 / 恢复。
- 自定义 XBPQ 页移除「站源管理」重复入口（已统一在 我的 › 站源管理）。
- 新增靛蓝主题配色。
- 预置玻璃底栏折射着色器、dock 组件与 Android 倾斜传感器通道（组件代码已就位，尚未接入导航）。
- 文字标签宽度测量缓存组件已并入。

说明：页面转场、玻璃底栏实际接入、全链路性能优化（Go 核心 / 懒编译 / 封面去重等）因与 guoappxp 独有播放链路、导航结构强耦合，本轮未强行替换，待实机验证阶段逐项接入。

## 2.1.42+170

站源分组与管理入口调整（开发快照，待实机验证）。

- 站源选择面板、站源管理页与模块页统一按来源类型分组：小果模块 / XBPQ / JS 沙箱 / PY 沙箱 / 订阅源，不再按短剧、视频、黄果、成人分类；网盘分享划入小果模块，饭太硬 / TVBox 订阅独立成组。
- 「站源管理」移入 我的，位于听书与自定义模块之间；移除站源菜单里的管理模块项 / XBPQ / JS / PY 快捷入口，仅保留管理站源并与标题同行。

## 2.1.41+169

修复 PY 沙箱源加密流音频解码失败（开发快照，待实机验证）。

- PY 桥接此前丢弃蜘蛛返回的 CENC 内容密钥，红果系加密直链拿不到密钥，播放器报「Error decoding audio」且换线无效。现在按 JS 桥接口径解析并透传 `decryptionKey`（32 位 hex）。

## 2.1.40+168

起播预热与站源菜单标题调整（开发快照，待实机验证）。

**播放预热**

- 「预开下一集」开关此前没有被读取，关闭也照样预加载；现在按开关执行。
- 沙箱源（JS / PY）此前走内核预加载，内核直接返回空，开关等于无效；新增本机分片预热，起播后预取当前集与后两集的开头分片。
- 本机 HLS 代理命中预热分片时直接回放，切集少等首片；去广告开关与缓存互不影响。

**界面**

- 站源选择面板标题字号下调并限制单行，避免「全部站源」被挤成两行。

## 2.1.39+167

站源管理改为独立页面，补上分组、折叠、整组隐藏和校验（issue #24）。

**站源管理**（`source_manager_page.dart`）

- **统一入口**：把模块源、自定义XBPQ、JS / PY 沙箱源（以及编进包里的源）放进同一张列表；「自定义模块 › 已安装」右上角和「自定义XBPQ」页都能打开。安装、卸载、编辑仍回原页面，这一页只负责整理和体检。
- **自定义分组**：可以把单个站源移到别的分组、给分组改名、调整分组顺序、删除自定义分组；恢复默认分组时按站源类目自动归类。发现页 / 搜索页的站源菜单也跟着同一份分组显示。配置写进 `settings.json` 的 `sourceLayout`，备份导出 / 导入一并带上。
- **按分组折叠**：分组标题整行可点，手机 / 平板 / 电视遥控器都是点一下收起或展开；「已安装」模块列表也按同一份配置折叠，两个页面状态一致。
- **整组隐藏**：分组标题右侧提供整组开关，关掉就是把组里所有站源一次性关掉（仍写 `sourceSwitches`），发现、搜索、追剧、历史和下载入口立即跟随；模块源同时暂停正在下载的集。
- **站源校验**：右上角「校验站源」按每批 3 个并发拉一次目录，25 秒超时；失败的源单独归到列表顶部的「无效站源」分组，标题旁标「无效」，目录能拉到但为空的标「空目录」。
- **站源调试**：点站源打开详情，可单独「测试拉取」看返回条数 / 耗时 / 错误；自定义源可以直接点「编辑该源」改站点地址或爬虫规则。错误信息显示在详情里，方便判断是域名、规则还是模块版本问题。
- **电视端**：分组调整全部走对话框和上下移按钮，不依赖拖动；整行标题是焦点站点，遥控器确定键折叠，分组管理里也能整组显示 / 隐藏。

**测试**

- 新增 `test/source_management_test.dart`（默认分组、移动 / 恢复、改名 / 排序 / 折叠、JSON 往返、损坏配置兜底）和 `test/source_manager_page_test.dart`（折叠、整组隐藏、校验后归到「无效站源」）。
- `test/local_store_test.dart` 补充分组配置与整组开关重启存活，以及备份往返。

## 2.1.38+166

内置「网盘」py 源（22 站聚合 + 5 个免登直链引擎），装上就默认可见。

**PY 沙箱**

- **新增随包内置 py 源通路**（`py_source_service.dart` + `pubspec.yaml` + `assets/py/wangpan.py`）：以前 py 沙箱只有「从订阅 / 网址导入」一条路，内置脚本没法直接带进包。现在 `initialize()` 先把 `assets/py/wangpan.py` 播种到应用支持目录的 `py_sources/`，再由原有的 `_scan()` 自然收录，最后经 `PySourceGateway.refreshSources()` 注册成 `py:wangpan`。
  - **只播种一次**：版本号记在 SharedPreferences，播过就不再动——用户删掉内置源是明确意图，不能每次启动又给装回来。内置脚本内容有更新时把 `bundledVersion` 加一，老版本号对不上会覆盖重播。
  - **失败不挡启动**：资源缺失或缺少 `class Spider` 只写日记并跳过写盘，沙箱照常起来，用户仍可手动导入。
- **默认可见**：注册时 `available: true` 且不带 adult 标记，`LocalStore.sourceEnabled` 默认就是开启，不用手动拨开关；用户关掉后按开关记录保持关闭。

**网盘源本身**（`assets/py/wangpan.py`，4375 行）

- 22 个聚合站（玩偶 / 木偶 / 多多 / 欧歌 / 二小 / 虎斑 / 快映 / 花卷 / 卡卡 / 即刻 / 指南 / 双星 / 爱盼 / 觅盘 / 趣盘 / 盘搜 / 大盘搜 / 皮搜 / 小云搜 / 花园 / dmhy / BBS），搜索一次搜全部，结果角标带站名。
- 五个免登直链引擎：UC（`pr=UCBrowser&fr=wechat`）、夸克（`pr=pc&fr=wechat`）、小飞机（302 直链）、蓝奏云（过 `acw_sc__v2` 挑战）、移动云盘（HLS m3u8，播放时现取）。
- 夸克游客直链单连接限速，脚本内置本地并发流代理（96 线程、64KiB 块、48MiB 有界预读、慢块补拉），对播放器暴露标准 Range/206。
- 依赖 `requests`，已在内置 CPython 的依赖清单里（`scripts/build_windows.py` / `prepare_ios_python.py`），无需额外打包。

**测试**

- 新增内置源测试：元信息解析（显示名取脚本 `getName()`、标识取文件名保持稳定）、`pubspec.yaml` assets 登记、`getName` 两个分支。
- 新增默认可见测试：装上即 `sourceEnabled` / `allowsSource` / `sources` 三处均为真；手动关掉后保持关闭不被重新装回。
- Dart 静态分析 0 error / 0 warning。

**弹幕与播放器（开发快照，待实机验证）**

- 弹幕字号基准下调（竖屏 15 / 横屏 18），字号上限由 2.0 收到 1.6；行高改为「实际字高 + 描边/阴影留白」计算，同轨最小间隔随字号放大，并限制系统字体缩放对弹幕的放大，大字号不再和下一行压在一起。
- 切集时不再先 `stop()` 卸载视频轨，改为暂停后直接 `open()`，ExoPlayer 内核切集不再黑屏/卡帧约 1 秒；只有解析不到地址时才停止播放器。

## 2.1.37+165

Android ExoPlayer 的零拷贝输出与动态进度采样落地。零拷贝路径移植时就已正确（硬解走原生 SurfaceView 直通、软解才走 ImageReader，不会误走自定义 ImageReader 表面），这次补齐的是动态进度采样。**Kotlin 改动本机无 Android SDK，无法编译验证，需实机跑 `flutter build apk`。**

**Android ExoPlayer**

- **动态进度采样**（`ExoPlayerBridge.kt` + `android_exo_player.dart` + `player_video.dart`）：以前进度轮询固定 500ms，且 `setProgressInterval` 在 Dart 侧定义了却从未被调用，永远按默认频率唤醒。现在：
  - **按 UI 场景分档**：播放页可见 → 500ms（进度条、弹幕都靠它）；离开播放页（底部迷你条 / 后台）→ 2s，只够保存进度和画细进度条；传 `Duration.zero` 可完全关闭。由 `_ExoVideo` 在 `initState` / `dispose` 时驱动。
  - **引擎侧缓冲自动降频**：缓冲阶段位置不会动，按 500ms 醒来就是空跑；引擎在 `STATE_BUFFERING` 时自动把间隔拉长到至少 1s，省掉一半空转，进度条本来就该停着。
  - **就绪后重试**：`setProgressInterval` 在引擎 `create` 还在路上时先记下间隔，下一帧再补发一次，避免播放页挂载时引擎未就绪导致设置丢失。
  - `emitProgress` 已有值去重（位置/缓冲/时长都没变就不发），结合降频后，后台播放的唤醒次数显著下降。

- **零拷贝纹理输出**：核对确认移植的实现已达标——硬解且 API 30+ 走原生 `SurfaceView`（`setVideoSurface` 直通，零拷贝、支持帧率匹配）；非 30 硬解走 `TextureRegistry.SurfaceProducer`（SurfaceTexture，同样零拷贝）；只有软解才走 `ImageReader`（需要帧交付拷贝）。`useImageReader` 带 `software &&` 门槛，硬解不会误走 ImageReader 表面（#292）。

**修复**

- **去广告代理污染单测**（`playback_stream_proxy.dart`）：代理会真的 `bind` 一个本机端口，`testWidgets` 的 FakeAsync 把 `HttpServer` 内部的 idleTimeout 定时器当成「泄漏的 Timer」，`player_swipe_levels_test` 直接挂；`playback_session_test` 则因为地址被改写成 `127.0.0.1:port/hls/...` 而对不上断言。新增 `PlaybackStreamProxy.disabled` 测试开关（`@visibleForTesting`），播放流程类单测显式关掉，代理自身的行为仍由 `stream_proxy_byterange_test` 覆盖。
- **播放器报错换线的用例前提变了**（`playback_session_test.dart`）：`playbackEngine` 默认是 `compat`，报错时先「用同一地址重开」自愈，本来就不换线。该用例改成显式切到 `native` 管线再断言换线，而不是改断言迁就。
- **py 源 `meta` 字典取不到显示名**（`py_source_models.dart`）：`meta = {"name": "…", "id": "…"}` 这种新式写法（CatVod 规范）以前解析不出来，导入后显示的是文件名。`pyNameFromScript` 补上 meta 字典分支，键名大小写都吃。

**测试**

- Dart 侧静态分析 0 error / 0 warning；全量 66 个测试文件回归，56 个文件 388 项全部通过。
- 8 个 widget 测试文件因本机 Flutter SDK 的 `ink_sparkle.frag` shader 编译失败（`impellerc`：`Included file not found: flutter/runtime_effect.glsl`）无法运行，属 SDK 环境问题，与本轮改动无关（这 8 个在改动前同样跑不起来）。
- Kotlin 改动无本地编译环境，仅做括号配平与逻辑核对。

## 2.1.36+164

启动与重建再优化一批：媒体引擎惰性初始化、启动链并行、应用配置走窄通道（状态重建隔离）。**这几项都能在本机静态分析 + 单测验证，不需要实机。**

**启动性能**

- **媒体引擎（libmpv）改成惰性初始化**：以前 `main()` 一上来就 `MediaKit.ensureInitialized()`，它会同步加载几十 MB 的原生库，Windows 上直接把首帧拖后几百毫秒。现在改成首帧渲染完再预热（`lib/media_engine.dart`），真正创建播放器前由 `PlaybackHandle` 兜底拉起。老电视盒子加载失败也不再卡在 `runApp` 之前，起播时才显示原因。
- **启动链并行**：原来 `_initialize()` 是一条串行链——偏好 → 设备探测 → 内核 → Spider 桥 → support 目录 → LocalStore → JS 沙箱 → PY 沙箱，每步都等上一步。现在这五件事（内核初始化、偏好读取、support 目录、设备探测、两个沙箱）同时启动，只保留真实依赖的先后：Spider 桥等内核、LocalStore 等偏好 + 目录。启动耗时从「求和」变成「取最大」。
- 两个沙箱也改成互不依赖并行挂载。

**状态重建隔离**

- **应用配置改走窄通道**（`LocalStore.appConfig`）：以前 `app.dart` 顶层监听整个 store，任何一次 `_notify()`——保存进度（每 5 秒一次）、追剧更新、下载状态——都会重建 `MaterialApp` + `AppScope` + 外壳整棵树。现在拆成两条通道：`appConfig` 只在「外观 / 身份 / 站源」这类配置签名变化时才发，顶层只监听它；页面照旧监听整个 store，行为不变。
- 签名用字符串拼接而不是 record：`SourceSite.values` 每次 `arrange()` 都会重建列表实例，放进 record 会按引用比较、永远判成「变了」，等于没隔离。
- 加载完成时记一次签名基线，避免第一处 `_notify()` 因为 key 为空而误判「配置变了」。

**测试**

- 新增 5 项配置窄通道测试：主题 / 显示模式变化会触发、保存进度与追剧更新不触发、相同配置重复设置不重复触发。

## 2.1.35+163

性能与播放体验一批：单层预烘焙弹幕引擎、Go CENC 流式解密、切网/切后台恢复、详情页封面去掉飞入飞出、播放默认原比例、加载态不再露上一帧（#292、#336）。**iOS 画中画、Windows 切集闪退、ExoPlayer 零拷贝仍需对应平台实机验证。**

**性能**

- **弹幕改成单层预烘焙渲染引擎**（`lib/ui/player/danmaku_overlay.dart`）：原来是每条弹幕一个 `Positioned` + `RepaintBoundary` + `RenderProxyBox` + 两个 `Text`（描边一层、填充一层），N 条弹幕就是 N 套布局与合成开销，密集弹幕时掉帧明显。现在是**一个** `RenderBox`：每条弹幕第一次进可视窗口时用 `PictureRecorder` 烘焙成 `ui.Image`，之后每帧只 `drawImage`。滚出窗口的位图立刻 `dispose`，内存随并发弹幕数增长而不是总弹幕数。
- **Go 核心 CENC 流式解密**（`native/core/media_cenc.go`）：①`cipher.NewCTR` 每次调用都分配上下文，流式播放每 64KB 就要解一次，用 `sync.Pool` 复用 counter/密钥流缓冲；②小数据块（<128 字节）改成手工按块 XOR，不再建 XOF 对象；③新增 `applyAt(offset, data, cursor)`，顺序读时从上次的 sample 往后走，省掉每块的二分查找。计数器进位改用 `bits.Add64`，2^64 处不会回绕错位。流式调用点（`app_stream_cenc.go`）已切到游标版本。

**修复**

- **切网 / 切后台后播放一直转圈**（#336）：`_loader.load()` 在切换网络后可能永久挂起，`_loading` 卡在 true。①解析播放地址加了 25 秒超时，超时抛 `AppFailure` 走常规恢复；②记录 `_loadingSince`，回到前台时如果还在加载且已超过 8 秒，自动重新解析一次当前集。
- **点击播放时画面卡在上一帧**：换集时播放器实例是复用的（队列推进、standby 交换都不换 `Player`），纹理里还留着旧画面。现在 `PlayerVideo` 在 `session.loading` 时直接给黑底，不再渲染旧帧，遮罩淡入期间也不会露出上一集最后一帧。
- **详情页封面飞入 / 飞出动画已移除**：`DramaCover` 在详情页不再带 `heroScope`，打开时不做 Hero 过渡、返回时不飞回去。首屏少一个跨页动画，返回也不用等封面缩回。电视版详情页同步处理。

**播放比例**

- **默认按原视频比例显示，不再拉伸**：Android ExoPlayer 内核的 `_ExoVideo` 之前完全没用 `fit` 参数，纹理/PlatformView 直接铺满容器 —— 那就是拉伸，人物会被拉扁。现在和 mpv 路径共用同一套算法：按 `VideoFit.size()` 算出等比尺寸，再 `OverflowBox` 居中裁剪。默认 `VideoFit.auto` 即原比例，SurfaceView 与纹理两条路径都生效。

**测试**

- 新增 8 项弹幕排布测试：分轨、去重、空白丢弃、超长截断、非法宽度、轨道满丢弃、飞行宽度。

## 2.1.34+162

修复 Android 播放官方免费短剧时 ExoPlayer 报 `Invalid NAL length` 后反复回退 mpv，以及播放页加载圈的残影。**开发快照，需 Android 实机复测。**

- **加密片源直接走 mpv**：官方免费短剧会给部分片源下发内容密钥（CENC / `spade`），ExoPlayer 没有挂 DRM 会话，把密文当 NAL 解析就会报 `ERROR_CODE_PARSING_CONTAINER_MALFORMED: Invalid NAL length`。现在播放计划带 `decryptionKey` 时在打开前就换成 mpv，不再先报错再回退。
- **回退只尝试一次**：回退判据加上「当前确实是 ExoPlayer」；换到 mpv 后 mpv 的报错不会再被记成「ExoPlayer 失败」，切集也不会把已回退的会话重新交给 ExoPlayer。
- **加密片源不预入队**：下一集带密钥时不交给 ExoPlayer 队列预入，切集走常规流程交给 mpv。
- **加载圈残影**：播放页原来同时挂着「加载遮罩的转圈」和「卡顿时的转圈」，加载遮罩淡入/淡出时两个转圈叠在一起，看着像残影。现在竖屏、横屏、电视、桌面播放页都只保留一个转圈：加载时用加载遮罩，出图后卡顿才换成单个转圈，两者不再交叉淡入淡出。加载遮罩的模糊封面和转圈也各自加了 `RepaintBoundary`。

## 2.1.33+161

从 guoappxpx 移植站源模块接口第 2 版与动态域名机制，并给全版本模块请求补上逐跳重定向白名单校验与公网直连防 SSRF。**这次只改了 Go 核心与 Flutter 界面；`moduleAPIVersion` 从 1 提到 2，接口版本 1 的老模块照常安装运行。**

**Go 核心（`native/core`）**

- **模块接口第 2 版**：`moduleAPIVersion` 升到 2，同时保留 `moduleMinAPIVersion = 1`。清单接口版本在 1~2 之间都接受（报错文案变成「支持 1~2」），商店索引 `usable()` 也按区间校验，版本 3 的清单与索引条目仍然拒绝。
- **新增动态域名（`dynamicHosts`）**：清单可声明两档策略——`discovered` 只允许从清单写明的导航页里发现域名（导航页发现背书），`script` 由模块运行时自行注册。新增 `module_dynamic_hosts.go`：域名归一化与公共后缀收窄（`www.` 前缀、`*.pages.dev` 这类共享后缀按租户收窄）、`setDynamicHosts` / `dynamicHosts` / `discoveredHosts` 三个宿主接口、按清单指纹持久化到 `modules/.dynamic-hosts/`、清单策略变化后旧记录自动失效。接口版本 1 的模块看不到这三个成员。
- **动态域名接入各条链路**：站源解析（`ProviderSourceForURL` → `MatchesHost`）、指纹通道 `browser.source()`、媒体鉴权 `AuthorizesMedia`（动态域名按 `allowsURL` 的严格规则判协议/端口/认证信息）。一个域名只能有一个主人：`staticOwnerForHost` 拦住动态注册抢静态站源已声明的域名。
- **全版本逐跳重定向白名单校验**：`host.fetch` 跟随跳转时每一跳都重新过清单白名单，跨域自动砍掉 `Authorization` / `Cookie` 等敏感头；接口版本 1 的老模块同样受约束。`host.fetchText` 走目录请求通道时也挂同一套校验。新增 `noRedirect`（只取 302 与 `Location`，仅接口版本 2 可用）与 `resolveRedirects` 的发现记录。
- **公网直连防 SSRF**：带 `onlyPublic` 语义的请求在拨号层逐个校验解析出的 IP（`dialPublicSafeContext`），代理只放行代理自身地址（`wrapPublicSafeProxy`）；DNS 回解析到内网、`localhost`、保留后缀都直接失败。这套守卫覆盖直连 client、CDN 钉住通道、指纹通道与本机服务版共享 transport，指纹通道的 tls-client 拨号栈也单独挂了一份。
- **模块安装 / 详情带出动态域名权限**：`prepareModule` 与 `modules()` 返回 `api` 与 `dynamicHosts`（含 `active` 当前生效域名）；卸载时清掉持久化记录；`.dynamic-hosts` 目录不会被模块扫描器当成模块。

**App（Flutter）**

- `SourceModule` 新增 `api` 与 `dynamicHosts`，新增 `DynamicHostPolicy` 解析；`describeDynamicHostPolicy` / `isDynamicHostWarning` 统一生成安装页与详情页文案。
- 安装确认与模块详情新增「动态域名」一栏；详情页多了「当前动态域名」（列出已注册 / 已发现且正在生效的域名）。脚本自注册、允许明文 HTTP、带账号能力的模块标红提示。

**测试**

- Go 新增 `module_dynamic_hosts_test.go`：清单校验与接口版本门控、域名归一化与子域收窄、导航页发现端到端、脚本模式持久化与重启恢复、策略变更失效、全版本逐跳白名单、公网守卫拦私网 / 放行代理、索引接受 1~2 拒绝未来版本。
- Flutter 新增 `DynamicHostPolicy` 解析与文案测试。

## 2.1.32+160

修复 Android ExoPlayer 内核在字节范围清单（`#EXT-X-BYTERANGE`）上必然失败的问题：诊断里会看到 `ERROR_CODE_PARSING_CONTAINER_MALFORMED: Invalid NAL length`，然后自动回退 mpv。**去广告功能保留**，没有为了修这个把过滤关掉。

**Go 核心 / Flutter**

- **字节范围清单先展开再过滤**：这类清单里多个分片共用同一个文件，靠 `#EXT-X-BYTERANGE:<len>[@<offset>]` 的偏移切分。原来的去广告会删掉其中几片、重写时又把 URI 换成代理地址，偏移立刻跟内容对不上，播放器读出的就是「半个 NAL 单元」——ExoPlayer 直接判容器损坏。现在先把每片展开成独立地址（`video.ts#br=75232@0`），代理按 `Range: bytes=0-75231` 取原文件对应字节，去广告再按普通清单照常跑。两个功能都在。
- **省略偏移按规范续算**：`#EXT-X-BYTERANGE:2000`（不带 `@offset`）接在上一个分片末尾；换了文件则重置为 0。原来不处理这种情况，遇到就是错位。
- 分片指纹只看 host + 目录，不看片段，所以展开后去广告的判定依据不变，不会因为加了 `#br=` 就把正片误判成广告。
- 新增 10 项测试：字节范围识别（含大小写、注释误判）、展开（显式偏移 / 省略偏移 / 换文件重置）、`Range` 解析（含非法输入）。

## 2.1.31+159

从 guoappxpx 移植 10 项功能：Android 新增 ExoPlayer 播放内核并设为默认、退出播放页后继续播放、无痕浏览、DoH 兜底补 IP 端点、封面单字节 XOR 解密、追剧多季聚合、下载队列名额修正、站源模块批量重定向解析、本地切集复用队列（#144、#240、#244、#303、#311、#319、#323、#325、#329、#331）。**Android 端 Kotlin 未在本机编译验证，需实机跑一次 `flutter build apk`。**

**App（Flutter）**

- **Android 新增 ExoPlayer 播放内核，设为默认**：设置 › 播放 新增「播放内核」（ExoPlayer / mpv），默认 ExoPlayer。内核自带单实例队列无感连播与加密视频实时解密；遇到它处理不了的容器或编码（老式 FLV、异常时间戳的 HLS）自动回退 mpv 并从当前位置续播，用户不用手动切。回退只在报错时触发一次，不会来回横跳。
- **移除无效的 mpv「硬解（修正偏蓝）」**：该选项在多数设备上并不生效还容易黑屏，已从解码方式里删掉，连带清掉色度交换着色器。老配置里存过这个值会安全回落到「默认」，不会崩。
- **隐藏 Windows 端无效的「后台播放」开关**：Windows 没有可用的系统媒体会话回传通道，开关打开也没有实际效果。改为由 `MediaControls.backgroundToggleSupported` 统一门控，设置页与播放器面板都按它决定显不显示。
- **设置 › 播放新增「退出播放页后继续播放」**（非电视端）：播放中返回主界面时保持音频播放，底部出现迷你控制条——播放/暂停、下一集、关闭、点整条回到播放页，顶部带 2px 进度条。点控制条回播放页时接管的是同一个会话（`PlaybackHandle.forSession`），播放位置与线路都保留，不重新加载。停靠期间弹幕、预加载、健康轮询自动停，只留音频；锁屏、切到电视形态、切换用户资料时自动收掉。iOS / macOS / Linux 属开发快照，需对应平台实机验证。
- **本地已下载剧集切集复用预加载与队列**：以前 `_syncPreload` 里只要 `plan.local == true` 就直接清空预加载，本地剧集永远不预开下一集，每集切集都要重新打开文件、出现加载圈。现在本地与在线走同一条预开路径；ExoPlayer 内核下改用内核队列 `setNextItem` 预入队，切集时 `advanceNextItem` 直接推进，不重新 open。内核队列空时自动回退常规切集。
- **设置 › 用户 新增「无痕浏览」**（关闭 / 仅限制级 / 全部）：命中的站源不写观看记录、搜索记录、日记与本地缓存，退出或关闭后自动回退到开启前的站源。模式在启动时同步给内核，避免重启后短暂按普通模式落盘。
- **追剧页支持多季聚合**：系列剧封面右下角显示「在看第 N 季 / 共 M 季」，单季剧不显示。在看季按「最小未读季号 − 1」推算，全部看完停在最后一季不越界。编辑模式新增「清除未读」批量按钮，`markRead()` 也会一并清掉后续季未读。

**Go 核心（`native/core`）**

- **DoH 兜底补 IP 形式端点**（#331）：端点表从 2 个扩到 4 个，新增 `https://223.5.5.5/resolve` 与 `https://8.8.8.8/resolve`，并把 DoH 查询的 `ResponseHeaderTimeout` 设为 4s。系统 DNS 本身坏掉时（NODATA、超时、被劫持），连 `dns.alidns.com` 都解析不出来，只有 IP 形式那条能绕开系统解析器，否则兜底等于没有。红果设备注册走的就是这条链路。
- **封面解密支持首字节为密钥的单字节 XOR**（#325）：有些站源用第一个字节当密钥、剩下整段按位异或来加密封面，固定密钥那套解不出来。新增 `nativeDecodeSingleByteXORCover`，先用前 256 字节试解认出图片头再整段解，避免每个请求全量算一遍；优先级排在固定密钥 XOR 之后，不会抢走已有能解的格式。
- **下载队列名额不再把已完成任务算进去**（#303）：`unarchivedCountLocked` 以前把 `completed` 也算进名额，导致没有任何正在下载的任务时仍然提示「下载记录已满」。现在跳过 `completed` 与 `archived`。索引体积上限从 32MB 放宽到 96MB，旧索引仍能正常读取。
- **站源模块宿主新增批量重定向解析接口**：`host.resolveRedirects([...])`，HEAD 逐跳跟随最多 5 跳，跨域直接返回目标、同域继续跟，8 并发，上限 512 条。单个地址解析失败时保留原地址不抛错，模块自己判断要不要用。`Downloader.ResolveRedirect` 同步暴露在 `Host` 接口上。
- **`host.fetch` 响应补充最终地址字段**：`HTTPResponse.URL` → `jsFetchResponse.url`，模块现在能拿 `response.url` 当相对路径基准。站源常有 302 到别的域名再返回内容，用请求地址拼相对路径会错。
- **无痕浏览落盘过滤**：`writeCatalogDiskLocked` 与 `writeProviderStatesLocked` 会跳过无痕站源，目录、分类、推荐、站源状态都不落盘；退出无痕时 `clearIncognitoMemory` 清掉内存缓存与封面内存目录。新增 `setIncognito` action。
- 顺手修了一个既有崩溃：`Fetch` 在 `client == nil` 时（测试或极早期调用）`*base` 会空指针，现在退回直连 client。

**Android 原生**

- 新增 `ExoPlayerBridge.kt`（1137 行）与 `ExoSurfaceViewFactory.kt`：方法通道 `duanju/exoplayer` 共 15 个命令，三种 Surface 宿主（SurfaceView 直通 / SurfaceProducer / ImageReader）、首帧看门狗、不支持编码上报、低内存 LoadControl、帧率匹配。`MainActivity` 负责创建桥接、注册 `duanju/exo_surface_view` 并随 `onDestroy` 释放。
- `android/app/build.gradle.kts` 增加 media3 1.9.2 五件套（exoplayer / hls / dash / rtsp / smoothstreaming）。

**测试**

- Go 侧新增 5 组测试：DoH 端点表与端点失败续试、封面单字节 XOR（含固定密钥优先、非法输入原样返回）、下载名额（已完成/归档不计）、重定向解析（跨域/同域多跳/非法地址/最终地址字段）、无痕（模式校验、缓存清理、落盘过滤）。
- Flutter 侧新增 4 个测试文件：后台播放控制器（dock / take / stop / 环境同步，用真实 `PlaybackSession`）、追剧季数徽章、ExoPlayer 内核偏好、本地切集队列（含端到端队列探测）。

## 2.1.30+158

修采集站模块（如「资源采集Thomas」）一进播放就「画面异常，正在重试当前地址」；同时补上本地服务版自定义源缺的三项管理能力：逐条「首页显示」开关、单条导出、搜索选源的「全不选」。（开发快照，需实机验证）

**App / Go 核心（播放）**

- **根因不在模块，在播放清单的 TLS**：真机日志是 `[Stream] upstream_error v15.qqqrst.com … error=tls`。站源接口（GTS 证书）一直正常，唯独播放 CDN（`*.qqqrst.com` / `*.tscjzy.com`，Certum 证书）握不上手：一种是安卓证书库里缺 `Certum Trusted Root CA` / `Certum Trusted Network CA`，另一种是设备时钟跑偏、叶子证书还没生效。本地流服务因此回 502，播放器 `Failed to open`，`compat` 恢复只会 reopen 同一个地址，于是死循环那句提示。
- **媒体请求加证书兜底通道**（`native/core/network_media_tls.go`）：严格通道先照常走；只有证书类错误（`certificate signed by unknown authority` / `not yet valid` / `expired`）才换兜底通道重试一次。兜底通道自己校验——域名必须匹配、证书链必须挂到「系统根 + 内置 Certum 公共根」上，只有「时间」这一项允许夹到叶子证书有效期内再验一次，用来消化设备时钟跑偏；随便谁签的证书、域名对不上的证书一律拒绝。IP 地址没有 SNI 时退一步要求证书带 IP SAN。
- **兜底成功的 host 会记住**：同一 CDN 的后续分片直接走兜底通道，不会每个分片都先失败一次 TLS 握手。
- **日志能定位了**：`[Stream] upstream_error` 的 `error=tls` 后面多带 `cause=<x509 原文>`；首次触发兜底记一条 `network.media_tls_fallback`（含 host 与原因）。下次再出问题一眼看出是缺根证书还是时钟。
- 新增单测：时钟跑偏接受、未知 CA 拒绝、域名不符拒绝、`doMediaRequestWithClient` 走通兜底并记住 host；另有 `DUANJU_NET_TESTS=1` 时打真实采集站 CDN 拉清单的联网用例。

**本地服务版（网页端）**

- **自定义源能单独开关显示了**：自定义源列表每行加了「显示 / 隐藏」开关，和模块页共用同一份 `source-visibility.json`（`POST /api/source-visibility`，id 是 `custom:` 前缀）。关闭只影响首页站源下拉框与选源面板，记录、缓存、播放都不动。
- **自定义源能单条导出**：`GET /api/custom-sources/export` 现在接受 `?id=` / `?ids=`（逗号、空白、全角逗号都认），只导出指定的源；不带参数仍然导出全部。核心侧 `exportCustomMaccmsSources(ids)` 同步支持过滤，导出内容格式（`format` / `version` / `count` / `sites`）不变，导出的文件可以原样再导入。
- **导出文件名带源名**：单条导出时文件名叫 `duanju-custom-source-<源名或标识>-<日期>.json`，一次导出多条还是 `duanju-custom-sources-<日期>.json`。下载头同时给 ASCII `filename` 和 RFC 5987 的 `filename*`，中文源名不会再变成乱码。
- **搜索选源加了「全不选」**：面板里「全选」旁边多一个「全不选」，一键清掉所有勾选。`全选` 仍然等于跟随全部已开启的源（不写偏好）；一个都不勾算是明确选择，单独记在 `duanjuweb:pickedSourcesNone`，搜索会真的一个源都不查，并提示去勾选，而不是悄悄退化成「全搜」。
- 单条导出按钮的下载、失败提示、文件名解析统一走 `customSourceExportRequest()` + `downloadTextFile()`，右上角「导出 JSON」也改成同一条路径，少一份重复代码。

## 2.1.29+157

修复导入 `hg.json`（HGhubX v1 源包）后分类条只剩「全部」的问题，并让本地服务版也能导入、运行这类源。（开发快照，需实机验证）

**App（Flutter 沙箱）**

- **分类条不再等运行时**：HGhubX 的分类本来就是 `manifest.catalog` 的静态声明，网关直接从这里取，QuickJS 装载慢 / 超时也不会把页签拖成只剩「全部」；装载失败时 `ExploreFeed` 还会自动补一次延迟重试。
- **兼容旧版落盘的裸包**：早前版本 / 手工拷进 `js_sources` 的整个 `hg.json`（没有 `/*HGX-JSON-START*/` 标记）现在也能被识别成 HGhubX 源：分类照常出，装载时按包解析。普通脚本判定不变。
- 新增单测：裸包读回、旧格式分类兜底、真实分类名经过分类条组装后 5 个页签（`最近上新 / 热门推荐 / AI 短剧 / AI 漫剧 / 原创`）。

**本地服务版（网页端「JS 沙箱」）**

- **能导入 hg.json 了**：以前 `.json` 一律当订阅配置，hg.json 会被拆成「一堆脚本地址」或直接报「不是可识别的订阅配置」。现在三种入口（选文件 / 填网址 / 订阅包内的条目）都先按 HGhubX 源包解析，转成与 App 完全一致的带标记 `.js` 落盘，文件名统一为 `<包 id>.js`。
- **Worker 里就地跑 HGhubX**：`js-sandbox-worker.js` 认出包标记后，用 `importScripts('/web/hgx-prelude.js')` 装适配层、执行 `module.exports`、把能力表挂成 CatPaw `spider`。
- **插件先改成 async/await 再执行（这一版才真的能跑）**：`host.fetch` 在沙箱里只能是 Promise，而 HGhubX 插件全是同步写法——`const resp = host.fetch({...}); resp.headers['x-hg-public-json']`。上一版直接把插件塞进 Worker，`resp` 是个 Promise，读 `resp.headers` 就是 `Cannot read properties of undefined (reading 'x-hg-public-json')`。现在 Worker 先用 `web/hgx-async-transform.js` 把会发请求的函数改成 `async`、在调用点补 `await`，再执行；改写不动的写法（例如把 `host.fetch` 塞进箭头函数）会给出可读原因，而不是那个诡异报错。
- **改写器不复制逻辑**：`web/hgx-async-transform.js` 是 `lib/js_source/hgx_async_transform.dart` 的 ES5 移植，两份输出必须逐字一致。新增 `test/hgx_async_transform_js_parity_test.dart`：用 Windows 自带的 JScript 真跑网页那份，与 Dart 版比对改写结果、以及改写失败时的行号与符号；另外用真实的 `hg.json` 插件验过一次，两份输出 SHA-256 相同（35413 字符 / 5 个 async 函数 / 64 处 await）。
- **分类条有静态兜底**：`/api/js/sources` 会给 HGhubX 源带上一份 `manifest.catalog` 分类（跳过图文频道），Worker 装载慢或报错时前端直接用它画页签，不会再只剩「全部」。
- **适配层不复制逻辑**：`web/hgx-prelude.js` 与 `assets/sources/hgx_prelude.js` 字节一致，`scripts/build_web.py` 出包前统一复制，native/server 的 test 守住两份一致。
- 新增 Go 单测：包解析（裸 JSON / 分享口令 / 拒绝普通脚本）、转换后 meta 与分类、安装落盘与扫描、适配层副本一致性、改写器随 exe embed 且保持 ES5。

**内置在线仓库**

- 爱短剧订阅地址改成 `https://xduo.bbroot.com/idj/duo.json`（原 `https://xduo.bbroot.com/idj/duanju.json`）。旧地址归入历史内置地址，只保存着全默认配置的老用户启动时会自动升到新地址，自己加过仓库的配置不动。

## 2.1.28+156

修复 HGhub 订阅在 JS 沙箱里大面积跑不起来的问题（对着订阅里的 61 个插件逐个验证），并把同一套适配补到本地服务版。（开发快照，需实机验证）

**App（Flutter 沙箱）**

- **`export default hg =>` 被漏判，报 `SyntaxError: unsupported keyword: export`**：适配层原来只认 `export default function` / `export default (`，而 61 个插件里有 14 个用箭头函数导出。脚本被原样送进沙箱，第 1 行就语法报错——剧踪影院、奈飞工厂、极速追剧、豆花电影网等一批源都是这个原因。现在只要行首出现 `export default` 就按 HPP 处理。
- **补上沙箱缺少的浏览器全局**：`URL` / `URLSearchParams` / `atob` / `btoa` / `setTimeout` / `clearTimeout` / `setInterval` / `queueMicrotask`。JavascriptCore 与 QuickJS 只提供 ECMAScript 内建对象，26 个插件用 `new URL(...)`，看剧AI、黄果短剧、西瓜影视会报 `'URL' is not defined`。内置的 `URL` 按 RFC 3986 处理相对路径、默认端口、空段与查询参数，行为与浏览器一致。
- **「全部」页签不再报「分类 ID 无效」**：应用会在分类前插一个 id 为空的「全部」页签，插件收到空串会直接拒绝。现在退回插件的第一个分类（大片网、西瓜影视）。
- **嵌套分类拍平**：部分插件（avjb、xx9、j18 等）的分类是树形，父节点只作分组、取列表恒为空。现在只保留叶子节点，xx9 从「分类显示 4 个、列表全空」变为正常出列表。
- **播放失败的原因不再被兜底覆盖**：HPP 分集编号是 `hpp_` 开头的打包串，网关原来还会拿「源 id_集号」再试一次，把真实原因盖成「播放参数已失效」。现在遇到打包编号直接跳过这两种重试。
- **网页线路给出明确提示**：`kind: page` 的线路（西瓜影视、片库、创享影视的首条线路）提示「该线路只能在网页里播放」，切到该源的其它线路即可正常播放。
- 实测结果：61 个插件里 32 个能走完「分类 → 列表 → 详情 → 播放」；其余是本机网络连不上站点（`fetch failed`）、站点 403、只支持外部应用或图文爆料，均非适配层问题。
- 新增单测：箭头函数工厂识别、async 箭头工厂、字符串里的 `export` 不误判、适配层资源完整性。

**本地服务版（网页端「JS 沙箱」）**

- **订阅解析认 `plugins`**：`manifest.json` 是 `{"name":…,"plugins":[{"id":…,"url":"plugins/a.js"}]}`，服务端原来只认 `sources` / `js` / `scripts` / `list` / `data`，导入会得到「不是可识别的订阅配置」。现在六种写法都认，`plugins` 里的相对地址照旧按 manifest 自身地址解析（cfkua 代理前缀原样保留）。
- **Worker 里就地适配 HPP**：浏览器 Worker 也是「只认 CatPaw spider」的沙箱，插件直接丢进去会在第 1 行 `export` 语法报错。判据与 App 端一致（行首 `export default` / `export const meta`，`export default hg =>` 也算），求值前把导出语法还原成变量；适配层用 `importScripts('/web/hpp-prelude.js')` 装进 Worker 全局，末尾 `__hppMount(meta, __hppFactory)` 得到 spider。普通脚本源（含内置红果）原样进入，行为不变。
- **适配层不复制逻辑**：`web/hpp-prelude.js` 就是 `assets/sources/hpp_prelude.js` 的副本——`go:embed` 不能引用包外文件，所以 `build_web.py` 出包前统一复制，并有 test 守住两份字节一致，避免网页版和 App 端跑出不同行为。
- **「hg 订阅」按钮**：JS 沙箱页「内置订阅」栏加了与「小果订阅」并列的一键填入，地址与 App 端预设一致。
- 实测：61 个插件在模拟 Worker 环境里全部能改写并挂载出 spider（`export default hg =>` 的 14 个也在内）；真实服务导入订阅 61/61 成功；真实网络抽样 6 个，大片网、4k-av、hdmoli、剧踪影院、xx9 都能出分类与列表，apple.js 是站点连不上（`fetch failed`），非适配层问题。

## 2.1.27+155

JS 沙箱新增 HGhub（HPP 1.0）订阅兼容，原有的脚本源订阅保持不变。（开发快照，需实机验证）

- **内置订阅新增 `hg`**：设置 › JS 沙箱 › 从网址导入 的「内置订阅」多一项 `hg`，用法与小果一样（点一下只回填地址，再按「下载并导入」）；地址走 cfkua 代理，当前清单含 61 个插件。
- **订阅解析认 HPP 清单**：`{"name":…,"plugins":[{"id":…,"name":…,"url":…}]}` 这类 HGhub 清单以前会被当成「单个脚本直链」，现在能列出全部插件；`plugins/xxx.js` 这种相对地址按订阅地址解析，走代理时不会跳出代理前缀。
- **插件就地适配**：新增 `assets/sources/hpp_prelude.js`（纯 ES5 适配层，随包发布），把 HPP 的 `hg.http / html / crypto / codec / storage / endpoint / settings / env / log` 映射到沙箱能力，再把插件导出的 `media / search / home / catalog` 命名空间翻译成沙箱的 `spider` 契约。`export const meta` / `export default` 在求值前改写；分集播放参数用 `hpp_` 前缀打包，避免与 `$` / `#` / `$$$` 分隔符冲突。
- **分页按 HPP 的游标语义处理**：第一页不带游标，第 N 页复用上一页的 `next`。直接把页码当游标传，部分插件会报「游标无效」。
- **原有 JS 源不受影响**：不含 `export` 的普通脚本源原样执行，红果官方源、签名缓存与账号逻辑均未改动。
- 已知限制：`hg.storage` 目前是运行期内存态（重启后需重新登录）；`responseType: bytes` 只有 1 个插件使用，沙箱按文本返回会有损；依赖 `hg.webview` 的插件暂不支持（会抛 UNSUPPORTED）。
- 新增单测：HPP 清单解析、代理前缀下的相对地址、`hg` 预置只回填地址、HPP 识别不误判普通源、模块语法改写、适配后能挂出 `spider`、适配层随包发布。

## 2.1.26+154

移植 iDuanJu 的插件登录与播放管线，修复红果（以及其它带 CENC 的源）反复取流后播放失败。（开发快照，需实机验证）

- **idj 插件账号登录**：
  - 清单新增 `idjLogin` / `idjLoginUrl` / `idjCapabilities` / `idjCookieShare` 翻译，模块页对声明了 `permissions.login` 的插件显示「登录账号」。
  - 新增插件账号桥接：`authQrStart` / `authQrPoll` / `accountProfile` / `accountLogout` 直接调用插件导出函数；扫码登录展示二维码并轮询，网页登录（含 Cloudflare）在内嵌浏览器完成后把 Cookie 导入插件罐。
  - 模块 Cookie 改为**跨进程持久化**（`module-<id>-cookies`），并按 `permissions.cookieShare` 把登录站点的 Cookie 共享到播放/列表 API 域名。爱果短剧这类「第 2 集起必须登录」的源登录后即可继续播放。
- **修复红果反复取流失败**：根因是 idj 桥接只取了 `streams[0].url`，丢掉了流里的 `key`（CENC 内容密钥）。播放器解不了密 → 自动恢复不断 `play()` 要新地址 → 新签名地址覆盖旧地址 → 最终判「所有线路失败」。现在桥接透出 `cencKey`（Base64）与 `hlsKey`，并按高度给画质与变体；新增 `E_LOGIN_REQUIRED` → `source_login` 映射，未登录时播放页直接显示「去登录」。
- **播放管线（兼容模式，默认开启）**：
  - 核心新增取流合并缓存：同一集同一画质 45 秒内只解析一次，并发请求合并；显式恢复（刷新播放地址）绕过缓存。
  - 恢复次序改为 iDuanJu 的做法：先用**同一个地址重开一次**，再切线路/画质，最后才重新取流（且每个播放会话只刷新一次），避免「越取越失败」。
  - 设置 → 播放新增「播放管线」：兼容（iDuanJu 管线）/ 原生（原来的流程），原播放器保留为备选。
- 新增单测：CENC 密钥透传与画质选择、登录错误映射、账号命令分发、Cookie 持久化与 cookieShare、清单登录字段、取流缓存去重与并发合并。
- 已安装的旧 idj 插件需要更新一次（重新拉取订阅 / 更新），清单里才会带上登录字段。

## 2.1.25+153

继续补齐 iDuanJu 插件解析能力，修复「不能是异步函数 / 短视频不存在 / 未知列表」。（开发快照，需实机验证）

- **修复「模块函数 resolveMedia/catalogPage 不能是异步函数」**：根因是模块调用超时（站点卡住 60 秒）后，同一个 VM 被放回实例池，插件作用域里缓存的初始化 Promise（device / token 之类）永远停在 pending；下一次调用 `await` 它就直接报异步函数错误。现在超时/中断过的实例直接丢弃，不再复用；真正不结算的 Promise 也会报「无法完成（插件在等待不会返回的异步操作）」，并丢弃该实例。
- **idj 的 play 参数修正**：iDuanJu 的 `play({line, episodeId, id})` 里 `id` 是剧集 id，之前传成了 episodeId，插件按剧 id 查不到就报「短视频不存在」（韩国Pop / SOOP / SWAG / 肉短剧那一类）。桥接现在记录并回传剧集 id。
- **「全部」分类兜底**：应用自动插入的「全部」分类 id 为空，直接传给插件会被判「未知列表」。现在第一页用插件 `home()` 的 items 兜底，之后退回插件的第一个分类。
- **每模块 Cookie 罐**：iDuanJu 的 `host.http` 会自动带本插件收到的 cookie（游客 token、会话、CF clearance 都靠它），本站此前完全不带。现在按模块保存 Cookie 并自动附加、回写 `Set-Cookie`；同时提供 `host.cookie.get/set`。
- **最小定时器**：沙箱没有事件循环，插件里的 `await new Promise(r => setTimeout(r, ms))` 会永远挂起。现在给每个模块 VM 装上同步执行的 `setTimeout/setInterval/clearTimeout/queueMicrotask`（延迟忽略），Promise 能在本次调用内结算。
- **搜索联想**：桥接补上 `suggestions`，idj 的 `suggestions()` 映射到本站联想接口。
- **已装模块免重装**：桥接加版本标记 `idj-bridge-2`，加载旧安装包时自动去掉旧桥接并补当前版本（幂等），已装的 idj 模块不用卸载就能拿到 play/category 新映射。
- 新增单测：空分类兜底、play 传剧集 id、Cookie 罐、定时器结算、未决 Promise 报错、超时实例不复用。
- 已知限制：汽水短剧的 `bootstrap HTTP 428` 是 Cloudflare 人机验证，本站手机端还没有给模块自动过 CF 的浏览器通道（JS 沙箱那套不能直接复用到模块），需要先人工过一次验证或换线路。

## 2.1.24+152

修复本地服务版播放「官方免费短剧」（红果）时提示「播放失败：manifestLoadError（已尝试全部 1 条线路）」。（开发快照，需实机验证）

- **根因**：红果片源是 CENC 加密 MP4，浏览器不能直接播，服务端要先用 ffmpeg 转成 H.264 HLS。转码刚启动、`index.m3u8` 还没写出来时，`/api/live/<任务>/` 直接回 404；hls.js 第一次拿不到清单就判 `manifestLoadError` 并换线（只有 1 条线时直接弹播放失败），根本等不到转码完成。用带签名 + ffmpeg 的本地服务版可 100% 复现。
- **修法**：`/api/live/<任务>/index.m3u8` 改为长轮询——清单未就绪时最多等 45 秒再返回，等到就返回真实清单；ffmpeg 已退出仍没有清单才回 502（真失败）。转码计划的清单重试上限从 3 次提到 8 次，机器慢一点也不会一次判死。
- **实测**：本地服务版（带签名 + ffmpeg）打开红果短剧，播放器拿到真实清单，`duration=41s`、`readyState=4`、播放进度正常推进，不再出现 manifestLoadError / levelEmptyError。
- 新增单测：未就绪时长轮询等待、转码失败返回 502。

## 2.1.23+151

修复 iDuanJu 插件转换后的兼容性：补齐 `host.html` / `host.crypto` / `host.codec` 等宿主能力，音乐类插件不再被装成空站源。（开发快照，需实机验证）

- **补齐 idj1 宿主能力**：此前垫片只补了 `host.http.request`，插件一调 `host.html.parse` / `host.crypto.md5` / `host.crypto.aes` 就报 `Cannot read property 'parse' of undefined`（57 短剧）、`'md5' of undefined`（糯米短剧）、`'aes' of undefined`（黄瓜短剧）。现在垫片实现了：
  - `host.html.parse(text, baseUrl)`：返回 `select` / `selectFirst` / `text` / `attr` / `html` / `outerHtml`，支持标签、`#id`、`.class`、`[attr]` / `[attr=v]` / `^= $= *= ~= |= !=`、后代 / `>` / `+` / `~` 组合符、逗号分组、`:first-child` / `:last-child` / `:nth-child()` / `:not()` / `:contains()`；`text()` 按 libxml 口径折叠空白。
  - `host.crypto`：md5 / sha1 / sha256 / hmac / aes（cbc / ecb / ctr，pkcs7，utf8 / hex / base64 互转）/ randomHex；GCM 与 RSA 暂不支持时抛出可读错误。
  - `host.codec`：base64 / hex 互转、`base64Encode` / `base64Decode` / `hexEncode` / `unpackPacker`；`host.m3u8.parse`、`host.url.resolve` / `encodeForm`、`host.cookie` 兜底；`console.*` 归到 `host.log`。
  - `host.storage` 改走模块持久状态（`loadState` / `saveState`），糯米这类要缓存 token 的插件重启后不用重新握手。
- **音乐 / 漫画 / 直播插件不再装成空站源**：订阅解析阶段直接过滤 `type` 为 music / comic / live 的条目，安装时也会按清单 `type` 再挡一次，避免再出现「QQ 音乐 → 站源暂未返回剧集」。
- **CommonJS 写法的插件也注入兼容垫片**：此前 `module.exports` 风格脚本原样返回，不补 `host.html` 等成员，装了也跑不起来。
- **已安装的旧 idj 模块免重装**：旧版装下的 `main.js` 里固化的是旧垫片，升级后模块加载时按清单 `idjType` 自动补一份新版（带幂等标记），不用卸载重装。App 与本地服务版同一套 `native/core`，行为一致。
- **入口脚本支持子目录**：`entry` 为 `js/main.js` 这类相对路径时不再退回 `main.js`；仍拦截绝对路径与 `..` 越界。
- 新增单元测试：不支持类型过滤、垫片能力存在性、CommonJS 插件注入垫片。

## 2.1.22+150

在线仓库新增 iDuanJu（i短剧）订阅兼容，现有 index.json 仓库不受影响。（开发快照，需在对应平台实机验证）

- **在线仓库可直接填 iDuanJu 订阅地址**（如 `https://xduo.bbroot.com/idj/duanju.json`）：自动识别顶层 `plugins` 格式并转成模块条目，不再因为缺少 `repo`/`tag`/`sha256` 被整批过滤成「仓库里还没有模块」。
- **内置在线仓库调整**：去掉「真果鉴」，换成「爱短剧」（`https://xduo.bbroot.com/idj/duanju.json`）。老用户的全默认配置会自动升级；旧真果鉴地址归入历史内置地址，仍可手动加回。
- **内置仓库不显示具体网址**：在线仓库列表里内置项只标「内置仓库」，地址不再铺在设置页上；点「编辑」时编辑框仍会预填原地址，可正常查看与修改。App 与本地服务版同步。
- **修复安装模块后打开提示「当前用户无权访问」**：根因是 iDuanJu 插件桥接返回的剧集缺少 `source`（只给了裸 id），详情页拿空 source 判断权限就被判无权。现在桥接按本站约定补上 `source` 与「模块ID:源内ID」格式的 id；同时在模块运行时加了一层通用兜底，任何模块漏写 `source` / id 前缀都会被自动补全，不再只修 idj 一家。限制级站源仍默认关闭（内置与已装模块一致）。
- **iDuanJu 插件自动转换成本站模块**：安装时下载清单与入口脚本，把 `export default` 改写为 `module.exports`，并注入兼容垫片把 `host.http.request` 映射到本站 `host.fetch`；`home`/`category`/`search`/`detail`/`play` 自动映射到本站的分类、列表、搜索、详情与取流接口。
- **类型与权限映射**：`type` 映射为站源类目（短剧/视频），`permissions.http` 与 `permissions.media` 合并进域名白名单，`adult` 原样保留；漫画插件明确提示暂不支持。
- **相对清单地址补全**：订阅里写成相对路径的 `manifest` 按订阅地址补成绝对地址。
- 模块运行时支持返回 Promise 的异步函数（已完成时直接取结果），此前一律拒绝。
- 网盘分享解析按自然顺序排列集数，「第 2 集」不再排到「第 10 集」后面。

## 2.1.21+149

PY 源名称解析改为三级兜底；导入时取消键可用，不再卡死。

- **名称解析优先级**：`getName()` → `NAME` / `name` 字段 → 文件名。之前只认 `getName` 和小写 `name`，漏掉了 TVBox 脚本常用的 `NAME = "…"` 大写写法。
- **导入中可强制取消**：之前导入时取消键被禁用（`onPressed: null`），用户只能等全部跑完，某一条卡在网络请求里就彻底卡死。现在：
  - 取消键在导入中始终可点，文案随状态变化：`停止导入` → `强制关闭`
  - 第一次点请求停止：当前这一条跑完就收尾，已装好的保留
  - 第二次点强制关闭弹层：应对某一条彻底卡住
  - 返回键等同取消键，不再毫无反应
  - 导入期间焦点停在「取消」上（它是唯一还能用的按钮），避免 TV 遥控器失去落点
- 配置仓库的 `scripts/update_xiaoguo.py` 同步了新的名称优先级，保证清单名与沙箱显示一致。

实测：`getName` 优先于 `NAME`、`NAME` 优先于小写 `name`、`file_name` 变量不会误取、`getName` 返回变量时退回 `NAME`、都没有时用文件名，7 组用例全部正确；`hongguoxian.py` 解析为「红果短剧」。

## 2.1.20+148

修复构建失败：勾选弹层的两个 import 路径少写了一层。

- `subscription_picker_dialog.dart` 位于 `lib/ui/settings/`，却写成了 `import '../subscription_models.dart'`（指向不存在的 `lib/ui/subscription_models.dart`）和 `import 'focus_ring.dart'`（`focus_ring.dart` 在 `lib/ui/widgets/` 下）。改为 `../../subscription_models.dart` 与 `../widgets/focus_ring.dart`。
- **新增 `scripts/audit_imports.py`**：静态校验 `lib/` 与 `test/` 里所有相对 import 的目标文件是否存在。这类错误编译器会直接拒掉，但本地没有 Dart 工具链时完全看不见，只能等 CI 跑两分钟构建才发现。已接入 `build.yml` 的 `checks` job，排在 `audit_stretch.py` 之后。
- 校验器本身也修过一次：第一版只认 `./` 与 `../` 开头的导入，漏掉了同目录写法（`'focus_ring.dart'`）——而这正是本次构建失败的第二条。

## 2.1.19+147

JS / PY 沙箱导入订阅时先列出条目让用户勾选，导入过程实时显示进度。

- **导入列表**：订阅解析后先弹出「选择要导入的脚本源」，每条一个复选框（显示名 + 文件名 / 主机），顶部一个全选开关。默认全选，也可以逐条取消。
- **右上角实时进度**：导入时标题栏右侧显示 `已导入 3，剩余 5，共 8`，每装完一条刷新一次。全部成功才关闭弹层；有失败则留在弹层里列出原因，方便只重试失败的。
- **TV 方向键**：上下在条目间线性移动（不用几何遍历，弹层里几何遍历常从最后一条直接跳到按钮），左右在全选与导入之间移动。打开弹层就把焦点放到第一行，不用先按一次方向键。
- **防焦点丢失**：每次重建后检查焦点是否还落在弹层内的节点上，掉了就拉回列表首项。`KeyUpEvent` 一律忽略，避免一次按键触发两次。导入期间焦点固定在「导入」按钮上，并禁止返回（中途退出会留下装了一半的状态）。
- 本地 `.json` 订阅与网址订阅走同一套流程；相对地址会解析成绝对路径并校验不越界，越界条目在顶部提示，不阻断其它条目。
- 单个脚本直链没有选择余地，仍然直接导入，不多弹一层。
- `SubscriptionFetch` 把「致命错误」与「部分跳过提示」拆成 `error` / `notice` 两个字段。之前共用一个字段，导致有条目被跳过时 `success` 变成 false，整份订阅被误判为导入失败。

实测：`xiaoguojs/xiaoguo.json` 解析出 3 条（国产剧网 / 官方免费短剧 / 红果显季），`xiaoguopy/xiaoguo.json` 解析出 1 条（红果显季py）；裸地址写法没有 name 时退回文件名；进度文案 `已导入 0，剩余 3，共 3` → `已导入 3，剩余 0，共 3` 全部正确，剩余数不会为负。

## 2.1.18+146

修复构建失败：`adBlock` 传给了没有该参数的沙箱方法；同时修掉布局审计脚本自身的两个 bug。

- **编译错误**：上一版在 `NativeRepository.resolve` 里给沙箱 `resolve` 传了 `adBlock`，但两个沙箱网关都没有这个参数（`No named parameter with the name 'adBlock'`）。去广告现在由播放层的 HLS 代理统一处理，沙箱只负责拿到原始地址，所以正确的修法是**不再往下传**，而不是给沙箱加一个用不上的参数。
- **布局审计误报**：`scripts/audit_stretch.py` 用 `id(text)` 做缓存键。CPython 里字符串回收后地址会复用——198 个文件里有 47 对撞号，缓存串到别的文件上，于是报出的文件和行号是错的（CI 报 `downloads_page.dart:493` 的 Row，而那一行实际是 `bottom: false`）。改用文件路径做键。
- **审计脚本内存溢出**：修好缓存后脚本才开始真正全量扫描，随即 OOM。根因是 `match_paren` 对每个调用都从头扫一遍，整体 O(n²)。改成用栈一次扫完括号配对，整体 O(n)。
- **审计漏报**：`Padding` / `ExcludeSemantics` 这类只做包装、不改变可用尺寸的组件，原先会被当作「父级已收紧」直接跳过，导致 `Padding > Row` 在 Column 里的真实问题被漏掉。现在会穿过这些透明包装，继续找真正的布局父级。

实测：审计脚本现在能正确检出 `Row + stretch` 在竖向 `Column` 里的问题（含被 `Padding` 包住的情况），也不会误报被 `SizedBox` 收紧高度的写法；全量扫描 198 个文件不再 OOM。

## 2.1.17+145

「去广告」现在对所有源生效，包括 JS / PY 沙箱源。

- **问题**：去广告只实现在 Go 核心的 `nativeOpen` 里，只对核心自己创建的本地流会话生效。JS 沙箱、PY 沙箱返回的是站源原始直链，播放器直接连上游，那一层完全不介入——设置里开了去广告，沙箱源照样有广告。
- **做法**：新增 `PlaybackStreamProxy`，在 Dart 层给 HLS 播放地址包一层本机代理（`http://127.0.0.1:<port>/hls/<token>`）。代理去上游取清单、按来源指纹剔除广告分片、把分片地址改写成绝对地址再交回播放器。分片本身仍直连 CDN，只多一次清单请求，不额外吃带宽。
- 清洗规则与 Go 版 `app_adfilter.go` 完全一致：按「host + 目录」算来源指纹，取占比最高的作为正片来源，丢掉异源分片；占比低于 40% 视为结构不可信，放弃清洗；master 清单原样放行；纯前置贴片无法与正片区分，不猜删。
- 改写只动 URI，`#EXT-X-KEY` / `#EXT-X-MAP` 里的 `URI="…"` 也一并改写，带鉴权的源不会因此失败。
- **只接管 HLS**：mp4 / mkv / flv / ts 等确定是单文件的地址直接放行；无扩展名的 CDN 路径先探前 1KB，是清单才接管。开关关闭时不产生任何请求。
- 代理起不来时退回原地址——宁可没去广告，也不能不能播。
- 覆盖所有点播播放入口：起播、预开下一集、切集、失败重开。

实测 6 组去广告用例（混插异源广告 / 纯贴片同源 / 本来干净 / 分片命名差异 / master 清单 / 贴片在开头）与 Go 版行为一致；4 组地址改写用例（相对、绝对、根路径、KEY/MAP）全部正确。

## 2.1.16+144

PY 沙箱的显示名改为优先读脚本里的 `getName()`，读不到才用文件名。

- 之前 py 源的显示名完全由文件名推导，导入 `hongguoxian.py` 后沙箱里显示的是「hongguoxian」，而脚本自己声明的是「红果短剧」。现在按脚本正文解析显示名，与 JS 沙箱读 `meta.name` 的做法对齐。
- 解析优先级：`def getName(self): return "…"` → `self.name = "…"` / `name = "…"` → `meta = {"name": "…"}` → 文件名。
- 兼容常见变体：单引号、同行 `return`、返回类型注解（`-> str`）、`f` / `r` / `b` 字符串前缀。
- 不会误取：`getName` 返回变量时不硬猜（退回文件名）；`file_name = "…"` 这类普通变量不会被当成名字；只截 `getName` 方法体，不会拿到别的方法的 `return`。
- 源标识仍由文件名推导，改名不会让已有记录失联。
- 新增 `test/py_source_models_test.dart`，覆盖 12 种写法的解析结果。

配套的 config 仓库工作流（`scripts/update_xiaoguo.py`）用同一套优先级，清单里的名称与沙箱显示一致。

## 2.1.15+143

修多季不分季、Windows 端弹幕不显示。

- **多季剧「全部列入播放列表」**：红果系把多季做成「一季一条线路」，并在最前面塞了一条 `全季连播 1013集` 的合并线路。详情页默认展开第一条线路，于是把 1013 集全铺进播放列表，看起来就是「没有分季」。现在默认展开**季号最小的那条线路**（第一季），跳过「全季连播 / 合集 / 全集 / 连播」这类合并线路。
- **切季后仍显示第一季的分集**：切季时剧集 id 会带上 `#s2` 这样的季标记，但详情解析没识别，导致所有季都展开第一季。现在按标记选对应线路。
- **多季时集数错位**：`vod_remarks`（如「全140集」）是整部剧或某一季的数字，与当前线路无关。第一季实际 115 集却显示 140，会让用户以为少了 25 集。现在多季按该季线路的实际分集数显示，单季才用声明值补「未放出」提示。
- **Windows 端弹幕不显示**：py 源注册时 `SourceSite.danmaku` 被硬编码成 `false`，而播放页的弹幕按钮、`DanmakuController.supported` 都直接读这个标志——等于整条弹幕链路在入口就被关掉了。现在按支持注册，真正没有弹幕时显示「这段暂无弹幕」而不是把入口藏掉。
- `_supportsDanmaku` 的探测口径放宽：红果系的弹幕地址在 `playerContent` 里才出现，`ping` 根本看不到，之前会误判为「不支持」而丢掉 `danmakuId`。

实测（红果-合并集数带弹幕版）：7 条线路（全季连播 1013 + 六季 140/115/130/180/263/185），默认展开第一季 115 集；切第 2 季 130 集、第 4 季 263 集、第 6 季 140 集均正确；弹幕地址拉取到 119 条真实弹幕。

## 2.1.14+142

修复 Windows 版 py 源「加载很久然后执行超时」，并把 PY 沙箱的移动端布局收紧。

- **Windows 加载超时的真正原因**：蜘蛛脚本把自己的日志 `print` 到 stdout，和 RPC 回复共用同一条管道。中文 Windows 上 stdout 默认是 cp936，壳层按 UTF-8 解码会抛异常并**中断整个 stream**，此后所有回复都收不到；同时匿名管道缓冲只有几 KB，日志写满后 `print` 会阻塞在脚本自己的代码里，排在它后面的 RPC 回复永远发不出去。两者都会一路挂到 70 秒超时。
- 宿主启动时把真正的 stdout 句柄单独留给 RPC，再把 fd 1 指向 stderr：脚本所有 `print` / `sys.stdout.write` 都落到 stderr（壳层本来就在 drain），协议通道彻底干净。
- RPC 的 stdin 改为按字节读、显式 UTF-8 解码。之前中文 Windows 下 `sys.stdin` 按 cp936 解码，请求里的中文路径（如「红果-合并集数带弹幕版-修复.py」）会变成乱码，蜘蛛文件直接找不到。
- 壳层 `Process.start` 显式注入 `PYTHONIOENCODING=utf-8` / `PYTHONUTF8=1`，不依赖系统区域设置。
- Dart 侧 stdout 改用 `Utf8Decoder(allowMalformed: true)`：即使混进坏字节也只坏那一行，不会让整条管道断掉。
- 解释器启动加 20 秒上限，stdin 写入失败立即报错，不再无限等待或挂到 70 秒。
- PY 沙箱移动端布局：正文里三个等宽按钮（导入文件 / 网址 / 粘贴）会挤成两行，列表行右侧的「开关 + 3 个图标」又把脚本名压成每行两三个字。现在导入收进右上角 `+` 的弹层，脚本改成卡片：标题独占整行（最多两行），开关在右上角，启用/导出/卸载放到底部一行，与 JS 沙箱一致。

实测（红果-合并集数带弹幕版，中文 Windows，不设任何编码变量）：`status` 0.18s、分类 5 个、目录 20 条、详情 7 条线路、取流 1.8s，协议噪声 0，日志全部走 stderr。压力测试中脚本连续打印 615KB 日志，RPC 仍在 0.02 秒内回复。

## 2.1.13+141

py 源弹幕全链路打通，「全部」分类补齐。

- 修复 py 源弹幕完全不显示：红果系蜘蛛在 `playerContent` 里返回的是**列表**（`[{"name":"红果弹幕","url":"http://127.0.0.1:PORT/hg_dm?..."}]`），而不是单个地址字符串，之前契约层按字符串读，列表被整个丢掉。现在两种形态都认，且支持多条地址。
- 宿主新增弹幕地址回退：脚本没有实现 `danmaku` 方法时，宿主会回头调用 `playerContent`，从它的 `danmaku` 字段取出地址返回给壳层，不再一律返回空。
- 弹幕路由放宽：只要播放计划里带了弹幕地址（哪怕没有 `danmakuId`），也交给 py 沙箱去取，不再因为标识为空就判定「本集暂不支持弹幕」。
- 播放计划补上线路名与分集 token，弹幕回退需要原样把这两个值传回蜘蛛。
- 「全部」分类补齐：列表为空时用第一个真实分类回落取内容；分类本身为空时补一条「全部」，避免分类条整块空白。

实测（红果-合并集数带弹幕版）：详情 7 条线路（全季连播 1013 集 + 各季 140/115/130/180/263 集），播放地址为本机 `hg.mp4` 流，弹幕地址可拉到 119 条真实弹幕并正确解析。

## 2.1.12+140

修正 py 源的分集展示与播放失败提示。

- 分集总数按源声明的真实集数显示：站点常给出「共 140 集」但只放出前几集的播放地址（`accessible_episode_cnt`），之前详情页把「可播放的集数」当成总数，看起来像是只抓到 3 集。现在优先用 `vod_episodes`，取不到就从「全140集 / 更新至24集」这类备注里解析，并在可播放集数少于总数时明确提示「该源共 N 集，目前只放出前 M 集，其余需要源侧权限」。
- 播放失败给出可读原因：蜘蛛取流被限制时不会报错，而是返回站点首页（如 `https://hongguoduanju.com/`）当播放地址，播放器拿到后只会打不开。现在识别出这种占位返回值，直接提示「这个 py 源没有取到播放地址（源返回了站点首页，通常是源侧取流接口被限制或需要更新）」，不再把网页地址当视频流。

## 2.1.11+139

修复 Windows 版 py 源加载超时，补齐 py 源的「全部」分类、多季、弹幕，并与 JS 沙箱对齐订阅导入导出。

- 修复 Windows 版导入 py 源后一直加载、最终超时：首次调用常有多个并发（状态探测 + 目录 + 详情），而解释器启动没有加锁，每个调用各起一个 `python.exe`，后启动的把进程句柄覆盖掉，先启动那个进程的回复再没人读取，请求只能挂到 70 秒超时。现在启动过程串行化，重复调用共用同一个解释器；解释器意外退出时立刻唤醒所有等待中的请求，不再一路等到超时。
- 修复 py 源「全部」分类一片空：很多蜘蛛在 `homeContent(False)` 时只返回分类、不返回列表，于是预置的「全部」tab 没有任何内容。现在列表为空时自动退一步，用第一个真实分类去取首页内容；分类本身为空时也会补上「全部」，不再出现分类条空白的「没接上」观感。
- 修复 py 源多季不显示：红果系蜘蛛把多季做成「一季一条线路」（`vod_play_from` 写成「第一季 超清」）。现在从线路名解析季号并生成季切换，同时严格排除画质线路（超清 / 高清 / 标准 / 流畅 / 极速），单季剧不会再冒出 5 个假季；脚本自带 `seriesSeasons` 时优先用它。
- 修复 py 源弹幕不加载：蜘蛛通常在 `playerContent` 里返回本机 `danmaku` 地址，之前壳层完全没取这个字段，且弹幕路由要求 `danmakuId` 非空，导致永远不发起请求。现在播放计划带上弹幕地址，沙箱自己去取并解析（兼容 JSON 的 `items` / `list` / `time` 与 B 站风格 XML），弹幕判断也放行「只有地址、没有标识」的情况。
- py 沙箱与 JS 沙箱对齐订阅能力：导入弹层内置「小果」订阅（`xiaoguopy/xiaoguo.json`，地址可改镜像）；网址导入同时支持 `.py` 直链与订阅 JSON，按内容判断且只下载一次；导出改为勾选式订阅包（`xiaoguo.json` + 脚本），zip / 订阅配置 / 同目录脚本都能重新导入。
- 宿主脚本同步到 Android / iOS / Windows 三处，并新增 `seasons`、`danmaku` 两个可选动作。

## 2.1.10+138

修复 Android 安装后启动闪退，以及 Windows 安装包没有内置 CPython。

- 修复 Android 版打开即闪退（`libflutter.so is 32-bit instead of 64-bit`）：按 ABI 拆 flavor 出包后，Flutter 3.35 起仍会往 `defaultConfig.ndk.abiFilters` 写入 `armeabi-v7a / arm64-v8a / x86_64`，而 AGP 把 defaultConfig 与 flavor 的过滤集合取并集，导致单 ABI 的分包里混进别的 ABI 目录。64 位设备据此按 64 位启动，却拿不到 64 位的 `libflutter.so`，Flutter 的 ReLinker 从包内解出 32 位那份，启动瞬间崩溃。现在按官方开关 `disable-abi-filtering=true` 让 flavor 独占 ABI，并在打包脚本里硬性校验「一个分包只能有一个 ABI」，混入即终止发布。
- 修复 Windows 版 py 沙箱不可用：`scripts/prepare_windows_python.py` 一直没被调用，CMake 的 `if(EXISTS)` 判断直接跳过，装完打开只会提示「Python 运行时不可用」。现在 `build_windows.py` 在构建前自动备料内置 CPython 3.11（含 requests / pycryptodome / beautifulsoup4 / lxml / pyquery），已就绪时跳过下载；打包脚本校验 exe 旁的 `python.exe`、宿主脚本与上述依赖，缺了就拒绝出包，不再产出残缺安装包（CMake 侧缺运行时只警告，方便本地直接 `flutter run -d windows`）。
- iOS 构建同样补上 `prepare_ios_python.py` 调用，避免 iOS 包出现同一类「没有内嵌 CPython」的问题。
- 内置 CPython 目录 `windows/runner/python/` 加入 `.gitignore`，由构建期下载备料。

## 2.1.9+137

新增 PY 沙箱：导入 TVBox 方言的 .py 蜘蛛源，与 JS 沙箱并列。（开发快照，需在 Android / iOS / Windows 实机复测）

- 我的 › PY 沙箱：导入文件 / 网址 / 粘贴源码，列表内可切换当前源、开启隐藏、单源导出、卸载；顶部支持 zip 批量导入、导出全部与清空。站源菜单的「管理PY源」入口同 JS 沙箱。
- py 源以 `py:` 前缀挂成站源，目录 / 搜索 / 详情 / 播放走内嵌 CPython 执行蜘蛛（homeContent / categoryContent / searchContent / detailContent / playerContent），详情只展示第一条线路，多线路交给播放页切换。
- Android 用 Chaquopy（Python 3.11）内嵌 CPython，pip 预装 requests / pycryptodome / beautifulsoup4 / lxml / pyquery；iOS 复用内嵌 CPython 的 PythonBridge（`scripts/prepare_ios_python.py` 备料）；Windows 通过 `scripts/prepare_windows_python.py` 把可嵌入 Python 放到 exe 旁，Dart 以进程 JSON-RPC 调用。
- 运行时缺失的平台会显示提示，py 源仍可导入与浏览，但执行时报「Python 运行时不可用」。
- JS 沙箱弹幕兼容两种脚本返回：`items:[{id,text,timeMs}]`（内置官方源、红果合辑弹幕源用这套）与 `list:[{id,text,createTime}]`（协议文档用这套），不再因为只认 list 而把弹幕过滤成空。
- 红果合辑弹幕源修正弹幕通道：play 返回 danmakuId、把 series_id 编进分集 id（运行时按 scope 分实例，弹幕作用域拿不到详情的内存映射）。
- 已知限制：本地服务版（浏览器）暂未接入 py 源；py 蜘蛛能力受脚本与平台 Python 包限制。

## 2.1.8+136

电视端焦点与推荐页开关、移除内置红果模块，真果鉴站源仓库改为按明文读取。（开发快照，需在电视实机复测）

- 电视端新增 设置 › 外观 › 显示推荐页 开关，**默认关闭**：顶部导航只剩发现 / 追剧 / 我的，进首页不再整屏起播推荐流、不再和首屏抢解码器与网络；想在电视上刷推荐的人可以自己打开。手机、平板、桌面端不受这个开关影响，推荐标签照旧。
- 修复电视端焦点进了推荐页就出不来（右移不到旁边的「追剧 / 我的」，遥控器在页面里怎么按都没反应）：推荐页和推荐流播放器都会在挂载时抢焦点，而这层焦点节点占满整屏，方向遍历既找不到页内按钮，也退不到顶部导航。现在电视端不再让播放器整屏抢焦点，方向遍历的边界交回父作用域，并在页面顶部按「上」时把焦点交还顶部导航。
- 修复电视端推荐页右上角的「换一批 / 上一部 / 下一部」走不到：这三个按钮原来在整屏焦点节点的矩形内部，几何遍历永远找不到。现在页内每个按钮（包括浮层右侧的追剧 / 选集 / 全屏 / 弹幕 / 详情 / 设置）都是独立的焦点站点，可以逐个遍历。
- 修复电视端 JS 沙箱页焦点只能带着整页上下滑、走不到「启用 / 删除」：整块列表项原来是一个焦点节点，右侧按钮落在它的矩形里。现在文字区不吃焦点，开关、启用、导出、卸载各自可聚焦，上下键在卡片内逐个走（与模块页的卡片同一套做法）。
- JS 沙箱源的管理对齐模块源：每个脚本源一行卡片，带「开启 / 隐藏」开关（关掉后不出现在站源菜单、搜索与追剧里，脚本和记录都保留）、「导出」（只打包这一个脚本源）和「卸载」；启用逻辑不变，仍是同一时间只跑一个脚本。
- 本地服务版的「全部源」搜索补齐脚本源：可见源列表原来只有内置源、模块源和自定义源，脚本源（`js:`）跑在浏览器 Worker 里、不注册进核心，聚合搜索打不到它们。现在源显示接口把脚本源一并列出（带 `js:` 前缀，与模块源互不干扰），全部源搜索由前端另外并发查询脚本源，结果按标题并入同一份列表，来源标在卡片上；脚本源也能在「源显示」和搜索选源面板里开关。
- 本地服务版的 JS 沙箱页同步加上「显示 / 隐藏」开关与单源「导出」，「删除」改称「卸载」，与模块页的「已安装」一致。
- 不再内置红果模块：`modules/` 里的红果副本移除，安装包不再自带任何模块站源，站源统一由模块商店或 JS 沙箱安装。默认站源仍是 JS 沙箱的「官方免费短剧」（`js:hongguo`），开箱即用不受影响。
- 真果鉴站源仓库改成明文下发后，索引按普通 JSON 读取：保留旧 GCM1 密文的解密分支（兼容镜像和 CDN 上的历史缓存），明文索引在解析前会去掉 UTF-8 BOM 与首尾空白，免得一份合法索引被判成「索引格式无效」。

## 2.1.7+135

修复从详情返回推荐后的播放恢复，手机追剧页改为顶部切换，并为 JS 沙箱加上内置订阅。

- 修复「推荐播放 → 进详情 → 不播放直接返回」后推荐页显示「暂时无法播放 / context canceled」（#18）：播放加载器关闭时不再补发全局取消，详情页从推荐页进入时也不再在后台预开播放会话；真遇到被别的会话顺带取消时先自动重试一次，仍失败则提示「播放请求被中断，请重试」，不再把内核内部错误直接甩到界面上。
- 手机窄屏的追剧页不再用左侧 92px 竖栏切换「追剧 / 历史记录」（#19），改为页面顶部两段切换，内容区占满整屏；历史页在手机端保留自己的标题、编辑与清空入口，平板 / 桌面仍沿用左栏。
- JS 沙箱「从网址导入」新增内置订阅选择：输入框默认留空，点「小果」才填入对应的 `xiaoguo.json` 订阅地址（仍可手动改成镜像或分支），再点「下载并导入」按订阅批量安装脚本。
- 本地服务版的 JS 沙箱管理页同步内置订阅：新增「小果订阅」按钮，输入框默认留空，点一下填入同一份订阅地址，也可以手动改成别的订阅后再「导入订阅」。
- 修复本地服务版官方免费短剧源（`js:hongguo`）点开视频只提示「脚本执行失败」：服务端代发的响应头改为小写并补上 `headers.get()`，脚本能正确读到 `content-type`，不再把可用片源判成 `MEDIA_TYPE_INVALID`；取流失败的提示也按具体原因显示，不再一律落到「脚本执行失败」。
- 修复本地服务版 JS 源取流成功后播不了：代理地址 `/api/js/stream?u=…m3u8…` 会被当成普通视频直链交给 `<video>`，现在播放计划显式带 `mode`，播放页据此走 hls.js；红果等 CENC 加密 / HEVC 片源则复用服务端 ffmpeg 解密转码成 H.264 HLS 再播放。

## 2.1.6+134

推荐页改成截图里的沉浸式浮层，历史记录并入追剧页。（开发快照，需在对应平台实机验证）

- 推荐页按 THLRedGuo 的推荐流重做：整屏只有视频与一层浮层，左下角是站源、剧名、「第 N 集 · 共 M 集」与简介（点简介打开简介页），右侧竖排追剧 / 选集 / 全屏 / 弹幕 / 详情 / 设置，底部一条进度条，点画面暂停或继续。
- 推荐流翻页支持鼠标滚轮与按住上下拖动，桌面端一格翻一屏，PageUp / PageDown 保留；顶部保留「推荐 · 上滑换剧」与刷新、上一部、下一部，加载更多时显示细进度条，当前这部拉不到详情时可原地重试。
- 推荐流改从站源「全部」分类取流（官方源是 `tab_type 8`），不再走「推荐」分类（`tab_type 38`），因此可以无限翻页，滑到倒数第二部自动补页。
- 修复官方短剧源分类条出现两个「全部」：站源自己声明的「全部」（`app:discover:all`）不再与预置项并排显示。
- 历史记录并入追剧页：左侧竖排「追剧 / 历史记录」，右侧内容随之切换；底部导航去掉「历史」标签，外观设置里的「在主页底栏显示历史」一并移除。
- 追剧页新增「全部 / 想看 / 在看 / 已看 / 有更新」筛选，按观看记录派生（未看过、看到一半、已看完、有新集）；站源筛选挪到同一行右侧，只在多站源时出现。
- 追剧页标题改为「我的追剧 · 数量」，与截图一致。
- 修复推荐流上滑经常提示「这一部暂时无法播放：播放请求已取消」：取消播放以前会连带取消目录与详情请求，起播瞬间把预取的下一部详情打断；现在只取消播放线路，且换剧时清掉上一次的详情错误。
- 修复官方短剧源推荐流只有十几部、翻不出第二页：「全部」分类的翻页游标在 tab 上（`session_id` 与 `next_offset`），之前只从 cell 取，第二页会原样返回第一屏；取出后即可无限翻页。
- 模块红果等内核源恢复用各自的推荐接口取流，只有 JS 官方源走「全部」信息流，避免换掉模块已经调好的翻页口径。
- 「我的」页去掉最近观看海报区，完整记录仍在追剧页的「历史记录」里。
- 修复站源菜单里点「红果」（模块源）切不过去、发现页没变化：读取当前站源时会把模块红果自动改写成 JS 沙箱的官方源，选完立刻又被换回脚本源。现在模块红果与 JS 沙箱的官方源是两个互不顶替的站源，只有「还没选过站源」时才用脚本源当默认值。
- 修复换源后点开「推荐」还停在「暂时没有推荐 / context canceled」：推荐页与发现页当时共用同一个内核读取会话，换源瞬间两边互相取消，推荐页留下一条内部错误。现在推荐流用自己的会话标记，被取消时自动重试一次；错误文案不再透出 `context canceled`，并且切回推荐标签时如果还是空列表会自动重新加载所选站源。切走推荐标签时也会停掉该页播放器（与 THLRedGuo 的 `active` 判断一致），不再在后台出声。
- JS 沙箱订阅的 `url` 支持相对地址：`./xxx/xxx.js`、`xxx/xxx.js`、`.\xxx\xxx.js`（Windows 反斜杠）都严格按订阅 JSON 自身所在目录解析，重定向时用最终地址作基准；不再向仓库根目录或上级目录猜测。单个 `{"name":…,"url":…}` 写法现在能正确识别；JSON 里直接写 `".\hongguo.js"`（单个反斜杠，严格 JSON 属于非法转义）会自动修复后再解析，带 BOM 的订阅文件也能导入。只接受 http / https，`file://` 仍然拒绝。
- JS 沙箱导出改为「订阅包」：zip 里是 `xiaoguo.json` 与脚本本体同层，配置里的地址写成 `.\脚本名.js`，解压后整个目录可以直接给 App / 本地服务版读取。导入同时识别单个 `.js`、订阅 JSON 和订阅包 zip：包内有配置时按配置取包内脚本（相对地址不再联网），配置没提到的 `.js` 仍按 meta 逐个安装。本地服务版的 JS 沙箱同步补上「导入 zip / 本地配置」与「导出订阅包」，与 App 的包格式一致。
- 推荐页右上角的刷新改为「换一批」：从当前翻页游标往后取一组新的剧集，跳过这一轮已经展示过的内容，不再把同一组重新拉一遍并从第一部重播；翻到底后自动回到第一页重新开始，不会换出空列表（脚本与内核都会缓存第一页，所以必须往后翻页才能拿到新内容）。
- 修复切到「发现」等其它标签后推荐页还在后台出声：切走时会主动释放该页的播放会话并立即暂停播放器。之前只是把播放页从树上摘掉，真正的 `player.dispose()` 排在串行操作之后，遇到在途的网络请求会拖十几秒甚至更久，声音一直不停。
- 修复「推荐 → 详情 → 继续播放」双路音频（#17）：点推荐浮层右侧「详情」时先停掉推荐页这一路的播放器，再压详情页；详情页的「继续播放」不会再和路由下面的推荐流叠音。推荐页本身、当前第几部与翻页位置都保留，从详情返回后按观看进度把这一部接回来。
- 修复电视端安装后打开直接闪退（#16）：电视 / 电视盒子默认改用 Skia 渲染，连续两次没撑过首帧后自动进入安全模式；启动失败会把 `android.startup` / `android.crash` 写进 `files/logs/app.log`（「播放调试日记」里能直接看到这些行），方便把日志发回来定位。启动时设置系统栏、加载播放内核、投屏与 WebView / Spider 桥接改为失败不阻断界面，设置里的「兼容渲染模式」仍可手动切换（本机没有电视环境，需实机复测）。
- 修复手机开启电视模式后「我的」入口挤成一团：电视版入口不再把 8 个卡片固定塞进一行，而是按可用宽度自动折成 1~8 列（电视上仍是一整行），窄屏同时收窄左右留白，图标、标题与副标题都能正常显示。

## 2.1.5+133

首页与「我的」重排、新增推荐流，JS 沙箱的导入导出与默认源一并升级。

- 修复三种源（模块 / JS 沙箱 / XBPQ）都出现与站源设置不符的多余分类：`SourceCatalog.categories` 不再从已缓存剧集里反推 `local:xxx` 分类，分类条只保留预置「全部」与站源声明的分类，避免越浏览 tab 越多。
- 新增「推荐」标签：移植 THLRedGuo 首页的推荐流，整屏一部剧、上下滑动换剧，带上一部 / 下一部与 PageUp / PageDown 快捷键；站源支持推荐接口就用推荐流，否则退化成该源「全部」目录。推荐流按需挂载，不占启动首屏。
- 听书从底部一级标签移入「我的 › 听书」，功能不变（找书 / 书架 / 历史、播放条、下载），不再常驻首屏抢限流。
- 「我的」页去掉用户卡与「管理员 / 普通用户」标识，腾出的空间改为纯入口列表，自上而下依次是：最近观看 → 直播 → 听书 → 自定义模块 → 自定义XBPQ → JS 沙箱 → 网盘与订阅 → 下载 → 设置（宽屏两列仍是行优先同一读序）。
- JS 沙箱页省掉重复标题与描述里的「JS 沙箱」字样；导入合并成一个入口（.js 文件 / zip 压缩包 / 网址或订阅），订阅按远程 JSON 里的「名称 + 地址」批量安装，填成脚本直链时自动按单脚本处理；导出参照模块源管理，可勾选多个脚本源打成一个 zip，导出的包能直接再导入。
- 首页默认源改为 JS 沙箱里的「官方免费短剧」（`js:hongguo`），不再依赖商店里的模块红果：脚本在端侧跑，模块没装或站点抖动都不影响首页出内容。老用户存的是模块红果时启动会自动升到脚本版并写回，用户自己选过别的源则保持不动；脚本源被关掉或还没导入时仍退回模块红果。本地服务版的站源下拉默认值同步调整。
- 推荐页与 THLRedGuo 完全对齐：每屏给**完整播放器**（`PlaybackPage`，含进度条、暂停、选集、倍速、清晰度、弹幕等全部控件），不再是简化版；只有当前页挂播放器、相邻页只显示封面，与 THLRedGuo 的 `index == feed.index` 判断一致，避免多实例抢解码器与画中画状态。右侧保留详情 / 换一批 / 上一部 / 下一部快捷入口，滑到倒数第二部自动补页。
- 修复官方短剧源的推荐永远只有 10 部、翻不到下一页：`spider.recommendations` 之前优先取「推荐榜」，而榜单固定 10 条且 `has_more` 恒为 false。现改为走官方信息流（`tab_type 38`，漫剧 `32`），可无限翻页；榜单只在 AI 剧这一条分支保留，「推荐榜」也不再混进分类栏。

## 2.1.4+132

从 THLRedGuo 移植 JS 数据源沙箱（CatPawOpen / CatVodOpen 脚本源），App 与本地服务版都能直接载入第三方 `.js` 源并播放。（开发快照，需在对应平台实机验证）

- 新增 JS 沙箱：脚本在端侧独立 JS 上下文里执行，`spider.meta/home/category/detail/play/search/suggestions/rankingBoards/rankings/recommendations/seriesSeasons/feed/danmaku` 全部走脚本自身实现，取到的直链直接交给播放器，新增脚本源不需要重编内核。
- App 入口在「我的 › JS 沙箱」：支持导入 `.js` 文件、网络直链、粘贴源码，可启用 / 删除 / 清空 / 重新扫描，并显示最近的接口往来与失败原因。
- 本地服务版入口在顶栏「自定义源」右侧的「JS 沙箱」，同一套脚本以 Web Worker 运行，请求经 `/api/js/fetch` 代发（绕过 CORS、带 UA），播放流经 `/api/js/stream` 代理（透传 Range、改写 m3u8 分片地址）。
- 脚本源以 `js:` 前缀挂进站源体系：出现在站源菜单与「JS 沙箱」分组里，支持分类、全部源搜索、榜单、追剧、观看记录与弹幕，本机脚本不参与用户站源权限判定。
- 内置官方短剧源 `hongguo.js`（即 THLRedGuo 的 `assets/sources/hongguo.js`），首次进入沙箱自动安装。
- 官方源签名参数改为构建时经环境变量 `HONGGUO_SIGNING_CONFIG` 注入（GitHub 上同名 Secret，值为 `{"id":"…","material":"…"}`）：App 以 `--dart-define` 编译进包、沙箱无需再填；本地服务版以 `-ldflags -X` 写进 exe，不落盘 `signing.json`、网页端不显示密钥。仓库里的明文已从数据目录删除并加入 `.gitignore`，设置方式见 `SIGNING_SETUP.md`。
- 移除已失效的 `hongguo-web.js`（「红果短剧（网页）」）：网页公开接口已不可用，脚本、内置预设、本地服务版静态资源与 `pubspec.yaml` 里的引用一并删除，只保留官方 `hongguo.js`。
- 修复官方短剧源封面不显示：`js:` 源没有注册内核 provider，封面下载时会退回一个与封面站无关的默认 Referer，被字节跳动 CDN 判为盗链；现在这类源不再发送 Referer，按公开直链下载。App 端另加一层兜底：本地缓存失败时直接显示网络直链。本地服务版本来就让 `js:` 源封面走浏览器直链，不受影响。
- 修复官方短剧源系列多季不显示：`JsSourceGateway` 补上 `seasons()`（走脚本的 `seriesSeasons`），`core_bridge.seasons()` 对 `js:` 源分流到沙箱，详情页才能出现「第 N 季」切换。本地服务版同步在 `js-sandbox.js` 补上 `seasons` 动作、`app.js` 详情页补上「切换季」按钮组。
- 修复脚本源分类显示成 `find_drama` / `app:discover:*` / 「未分类」：分类名归一口径补上官方发现页与推荐流的内部标识，统一显示为「短剧 / 真人剧 / 漫剧 / AI 剧」。App 端改 `categoryNameOf`，本地服务版同步改 `js-sandbox.js` 的 `toDrama`。
- 修复官方源「推荐」「全部」里所有剧只显示「短剧」：`hongguo.js` 的 `feed` 与 `discoveryPage` 两条列表路径都没有输出题材，现统一由脚本内的 `collectSubTitles()` 从官方接口响应的 `tags` / `sub_title_list` 提取（不依赖 guoapp 站源实现，红果接口自身即提供该字段），列表卡片优先显示题材（如「家庭 · 都市」），题材缺失时才退回分类名；详情页也补上 `vod_tag`。
- 新增脚本源多线路支持（App 与本地服务版同步）：`vod_play_url` 用 `$$$` 分段的源，现在会展开全部线路、详情页出现「线路」切换条（≥2 条时）、播放时把真实线路名传给脚本的 `play(flag, ...)`，切换线路按新线路重新解析当前集。此前只取第一条线路，且 `flag` 恒为字面量 `'flag'`。
- 修复官方源报错「站源执行失败：`subTitleTags` is not defined」：`subTitleTags` 被定义在 `feed` 所在的闭包里，`discoveryPage` 在另一个闭包中调用它，跨作用域取不到；现统一改用顶层的 `collectSubTitles()`，并删除该别名。
- 默认仍启用官方源（功能完整，构建时已内置签名即可播）。详情页只带 `drama.id` 不带 `source`，本地服务版补了从 `js:<id>:<源内编号>` 反推站源的逻辑，否则会误判成「当前版本不包含此站源」。
- 「全部站源」面板右上角新增「管理JS源」入口，可直接跳到「我的 › JS 沙箱」管理内置 `hongguo.js` 与导入的脚本源；该入口不限制管理员。
- 修复 Android 出包：`android/gradle.properties` 的 `android.builtInKotlin` 改回 `false`，兼容仍在用旧版 `kotlin-android` 插件的 `flutter_js`，避免 AGP 9 构建失败。
- 修复 Android 出包的 JVM target 冲突：`flutter_js` 把 Kotlin target 写死成 1.8 而 Java 是 11，改用官方开关 `kotlin.jvm.target.validation.mode=warning` 把 KGP 一致性校验降为警告，不再中断 `:flutter_js:compileReleaseKotlin`。

## 2.1.3+131

移植 GoMovie 的详情页线路区块、播放加载体验与 UC 网盘，并修复黄豆模块请求体丢失。（开发快照，需在对应平台实机验证）

- 主页默认站源固定为内置红果：用户没手动选过站源时不再落到「列表第一个」，红果被关掉或不可用时才退回列表首个。
- 详情页新增「线路」区块，置于「选集」上方并统一 16px 边距：多线路源（TVBox、网盘展开）可在线路间切换，换剧时自动落到当前播放集所在线路。
- 修复 TVBox 多线路集数混编：同名线路不再并列成两条，重名追加序号、空线路名补「线路 N」，每集标题统一带线路前缀。
- 播放页首帧前改为模糊封面背景 + 实时状态提示（原来纯黑屏），横屏、竖屏、电视端与内嵌播放器一致；竖屏此前完全没有加载层。
- 新增线路切换 / 刷新文字提示：手动换线与自动恢复都会短暂显示「正在切换到线路 N/M」「当前线路卡顿，正在刷新播放地址」。
- 全部线路失败时给出排查建议（国内站源设为直连、海外站源检查代理），并在播放失败页新增「网络代理」快捷入口。
- 新增 UC 网盘：支持扫码登录、Cookie 登录、分享链接解析、目录浏览与直链播放，与夸克统一接入标准播放页；网盘页可按网盘分别登录、退出与清理临时目录。
- 网盘分享展示改为「个文件」并保留网盘原文件名与文件数量，不再显示成「集」。
- 修复「黄豆」等模块提示版本过低无法加载：宿主 `fetch` 现在支持 `bodyBase64`（模块把加密后的二进制请求体以 base64 传入），响应体声明 `binary` 时返回真正的字节数组而不是被转成字符串。
- 本地服务版同步覆盖以上改动：详情页「线路」区块（16px 边距）、播放器首帧前的模糊封面遮罩、全部线路失败的排查建议、UC 网盘账号与 Cookie 登录。
- 修复本地服务版网盘请求参数传错位置：`/api/netdisk/*` 从 URL query 读参数，前端原来发 JSON body，导致 `provider` / `cookie` 根本没传过去，登录与清理都落到默认的夸克上。
- 在线仓库支持加密索引：新增 `GCM1` 封包（`GCM1` + nonce(12) + 密文 + tag(16)，AES-256-GCM）解密，加密与明文仓库都能正常读取。内置的 guocheng1378 仓库换成真果鉴官方仓库 `https://guoapp.dpdns.org/modules/index.json`（加密下发），老用户的纯默认配置会自动升级。
- 内置红果更新到 1.0.7（补 `vas-lf-x.snssdk.com` 域名），爱看机器人更新到 1.0.5（修复列表解析，实测可正常出 24 条）。

## 2.1.2+130

移植 GoMovie 的网盘、TVBox 订阅与人机验证能力，并完善电视端焦点遍历与容错。（开发快照，需在对应平台实机验证）

- 修复主页「全部站源」面板移动光标时，方向键从站源跳到右上角管理按钮的焦点丢失。
- 修复自定义模块「已安装」卡片方向键无法依次停留在开关、导出、卸载、更新各操作项上的问题。
- 修复在线仓库管理里方向键只能上下切换仓库、无法横向移动到编辑与删除按钮的问题。
- 修复部分设备打开直播模块提示「can not open code」：把播放器底层报错翻译成可理解的提示，不再过滤 rtmp 等协议。
- 修复部分设备在自定义模块选择本地文件时提示「权限不够」：文件选择失败时给出可操作的提示。
- Android / iOS 端取消发现页顶栏与底部导航栏的滚动自动收起：在「我的」里上滑时不再把设置项盖住。
- 发现页、搜索页、详情页错误视图新增一键自愈引导：Cloudflare 人机验证、青空账号登录、网络代理设置。
- 新增应用内 WebView 人机验证弹窗与同指纹回环抓取：Android / iOS / macOS 遇到 Cloudflare 拦截时可点「完成人机验证」通过校验并自动重试。
- 新增 Android 原生 TVBox `.jar`（`csp_*`）Spider 插件桥接，可直接加载饭太硬等 `.jar` 订阅站点。
- 新增「饭太硬 / TVBox 接口订阅」：支持 JSON / 注释 / Base64 订阅配置解析，自动接入 CMS 与 T4 站源。
- 新增「网盘分享」：夸克扫码登录、分享链接直解，发现页可粘贴分享链接进入详情选集播放，支持一键清理临时转存目录。
- 修复 TVBox 订阅解析：字符串数字字段兼容（如 `0821.json`）、过滤 drpy `.js` 伪 T4 站点、图片尾 `**Base64` 用 LastIndex 稳健解析。
- 修复 TVBox 订阅加载并发竞态，补充 T4 `extend` 参数透传、纯 Base64 订阅解码、搜索无 `pagecount` 翻页、非 JSON 拦截页提示与 T4 播放解析兜底。
- 本地服务版同步支持网盘登录 / 分享直解 / TVBox 订阅，并在发现页错误提示里补充自愈引导。

## 2.1.1+129

补齐多端交互与播放体验：手机顶栏底栏更紧凑并随滚动收起，发现页、下载页与选集改为跟手翻页，新增音频播放页、白色色板、按站源单独代理与从头播放。听书、直播、投屏、自定义源、CENC 等既有特色保持不变。

- 手机端顶栏与底栏更紧凑；发现页往下翻收起标题栏和底栏，快速往回翻恢复。
- 修复 Windows 触摸屏左右滑切分类时内容停在半路。
- 下拉刷新往回推可收起并取消刷新，拉过触发点后不再必定刷新。
- 外观色板新增「白色」：浅色纯白底，深色中性色。
- 播放失败且已有进度时可点「从头播放」从当前集开头重试。
- 手机点开剧集恢复先进详情页；设置 › 播放新增「点开剧集直接播放」开关（电视以外可用，默认关闭）。
- 设置 › 代理可按站源单独设置连接方式，未单独设置的站源跟随全局。
- 发现页左右滑切分类不再等待加载，未加载完显示封面骨架并预加载相邻分类；每个分类独立滚动与下拉刷新。
- 发现页分类、下载页标签、详情页选集分组改为跟手翻页，左右两页同时可见；分类栏下划线随手指移动，选中文字颜色渐变过渡。
- Android 页面切换改为侧滑（新页从右滑入、上一页左移、过渡带圆角）；设置 › 外观可改回缩放。
- 分集多数有标题时选集单列显示标题，播放页顶部显示当前分集标题。
- 音频内容改用新的音频播放页：大封面、章节标题、进度条、倍速、上下集、选集、定时停止、下载、投屏，宽屏左右分栏；电视与小窗显示封面不再黑屏。站源可声明 `mediaType: "audio"`，未声明但只有音轨的也按音频处理。
- 修复站源每次返回不同签名封面地址时详情/播放页重复加载；直接播放音频不再多等 3 秒。
- 站源模块 `fetch` 可收发二进制内容，新增 `gzip`、`gunzip` 与 `host.sha512`。
- 修复 Android「硬解（修正偏蓝）」黑屏，改用着色器交换色度。
- 红果客户端版本更新到 7.4.5.32（模块 1.0.7）；模块版本号同步到 1.0.7。

## 2.1.0+128

本地服务版的导航与模块页按 App 端重排，并修好笔盒解码、选源重复弹出与商店模块点分类不出内容。

- 本地服务版顶栏改成一级入口：模块 / 自定义源 / 听书 / 直播 / 收藏夹。「源显示」不再单独占一项。
- 模块页新增「在线仓库」页签：内置官方仓库、guocheng1378、jqk4388 三个，可点选切换、编辑、删除、新增。
- 模块页分「已安装 / 在线仓库 / 内置」三个页签；模块源的显示开关、导出、卸载都在「已安装」里，源显示的职责并入此处。
- 自定义源页保留自己的启用、导出、卸载，不再挂「模块」页签。
- 修复本地服务版「选源」重复点击叠出多个弹层：现在改为单例面板，点击弹出、再点收起。
- 修复笔盒模块报「笔盒接口数据解码失败」：`aesCbcDecrypt` 不再由宿主去 PKCS#7 填充。站源模块自己会 unpad（beabox、yeguo、huangdou 都这么写），宿主提前去填充会让它们的长度校验直接失败。加密仍自动补齐。
- 修复在线仓库安装模块全部超时：模块文件的多个镜像原来共用一份总超时，`fastly.jsdelivr.net` 在部分网络会卡满 30 秒，把预算耗尽，后面能用的 `raw.githubusercontent.com` 与 `api.github.com` 根本没机会尝试。现在每个镜像单独 6 秒超时，并把实测最快的 `raw` 排到第一位。
- 修复点分类报「内容分类无效」：商店里 `maccmsweb` 模板模块（花生、网果、伍果、发果、360zy 等）只导出 `categories` / `catalogPage` / `detail` / `search`，没有 `validCategory`。宿主原来在「模块没导出该函数」和「provider 还没创建」两种情况下都判 false，导致模块自己报的分类点进去就被拦。现在这两种情况都按分类 id 形态校验放行，真正的判断交给模块的 `catalogPage`。
- 修复列表报「站源暂未返回剧集，请稍后刷新」：这类模块的清单只写 `base`、`baseUrl` 留空，`providerBaseURL` 因此返回空串，`RehostProviderURL` 拼不出地址，候选列表直接变空，请求静默失败。现在清单基址取 `baseUrl` 或 `base`，候选地址也始终保留原始地址兜底。
- 分类菜单不再出现两个「全部」：模块 `categories()` 返回的空 id 条目（`[{id:"", name:"全部"}]`）会与预置的「全部」重复，现已按 id 去重；模块只给一条「全部」也不再当成「站源暂未返回内容分类」报错。
- 修复并发搜索时可能卡死：`exportsFunction` 判断模块是否导出某个函数时用 `context.Background()` 取实例，实例池只有 4 个，全被占用时会永久阻塞。现在改为带 5 秒超时。

## 2.1.0+127

补齐 guoappcheng 商店模块的解析能力，移植 TLS 指纹与短链浏览器验证，并让官方仓库重新出现在在线仓库里可切换。

- 新增 `host.hmacSha256(key, data)`：真果·鉴等用 HMAC 签名的模块不再报 `object has no member 'hmacSha256'`。
- 补齐 `Uint8Array.prototype.concat`：goja 缺这个方法，黄果旧版等模块拼 AES 密钥时报 `Object has no member 'concat'`。
- `aesCbcEncrypt` / `aesCbcDecrypt` 改为按 PKCS#7 补齐与去填充，与 Node、Java 的默认行为一致；之前明文长度不是 16 的倍数会直接报「AES 向量或数据长度无效」。
- 模块没导出 `resolveMedia` 时，回退使用 `detail` 里给的 `chapter.videoUrl`，不再报「模块未导出函数 resolveMedia」。
- `fetchText` 兼容 `fetch` 的写法（`method` / `headers` / `anyStatus` / `limit` / `followRedirects` / `timeoutMs`），并返回 `status` 与 `headers`。
- 清单缺 `adult` 字段时按「非限制级」接受，商店里不写该字段的模块不再装不上。
- TLS 指纹通道补上 `hostSuffixes`：清单用 `aliases`（精确域名）与 `hostSuffixes`（子域名）声明的域名都走 Chrome 指纹，媒体 CDN（如 `*.mxcontent.net`）同样生效。
- 支持 `browser://<短链>` 分集地址：应用先用浏览器走完 Cloudflare 挑战，把落地地址写回 `pageUrl` 再解析直链。Android / iOS / macOS / Windows 用应用内 WebView，本地服务版用浏览器窗口。
- 内置在线仓库新增「官方仓库」（guoapp-modules/index），与 `guocheng1378`、`jqk4388` 并列，可在「在线仓库」里切换；只存过旧默认的配置会自动补齐，自己改过的配置不动。
- 站源分组在本地服务版补齐：首页站源下拉框按清单的 `group` 折叠成 `optgroup`，黄果系三个源归到「黄果」一组，与 App 端一致。
- 本地服务版搜索页新增「选源」：可逐源勾选参与并发搜索的站源（含模块与自定义源），与 App 端的站源勾选条一致。
- 修复部分模块请求时 `providerHosts` 未初始化导致的崩溃。
- 修复 Windows 构建在 VS 18（MSVC 14.51）下失败：C++/WinRT 仍在用 `<experimental/coroutine>`，微软把它的弃用断言升成了硬错误（C2338 / STL1011），`flutter_inappwebview_windows` 因此编不过。`windows/CMakeLists.txt` 加了微软官方的 `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` 开关。

已用 guocheng1378 商店的 48 个模块实测：全部可安装、可加载，站点可访问的模块都能出播放地址。搜索页「全部源」已加测试锁住：必须覆盖所有可见模块与自定义 XBPQ 源。

## 2.1.0+126

模块与站源的分工再收一刀，并修好 guoappcheng 商店模块装不上/跑不起来的问题。

- 「全部站源」面板右上角改成两个入口：「管理模块项」去自定义模块、「管理XBPQ」去自定义XBPQ（原来只有一个「管理站源」）。
- 自定义XBPQ 页只保留自己添加的源与「管理自定义XBPQ」，不再列模块安装的站源——那些开关在「我的 › 自定义模块 › 已安装」里。
- 自定义模块的「已安装」按类目分段（短剧类 / 视频类 / 黄果类 / 成人类 / 未分类），导出、卸载、可见性开关都保留。
- 内置两家在线仓库：`guocheng1378`（guocheng1378/guoapp-modules）与 `jqk4388`（jqk4388/guoapp-modules-private）；只存过旧默认（官方镜像）的配置会自动升级成这两家，自己改过的配置不动。
- 修复安装 guocheng1378 商店的模块报 `object has no member 'manifest'`：模块脚本可以正常调用 `host.manifest()` / `host.baseUrl()`，读清单里的 `config`、`base`。
- 修复报「未知的模块能力 suggest」：`suggest` 按搜索联想处理，`routes` / `homefeed` / `calendar` / `skippreset` 按已知但不实现放行，不再拦安装。

## 2.1.0+125

模块改为独立入口，与站源解耦（issue #7）。

- 「我的」新增「自定义模块」入口，与 下载 / 直播 / 设置 平级；模块页不再套在站源页的页签里，层级从三层降到两层，停留在模块页改窗口尺寸后页签与列表失去响应的问题随之消除。
- 原「站源」页改名「自定义XBPQ」，去掉页签，内容仍是内置站源开关与自定义源管理，导入、导出、增删改等功能一个不少。
- 发现页空态文案改成「我的 › 自定义模块」「我的 › 自定义XBPQ」，安装引导直接打开自定义模块页。
- 老用户升级后第一次启动提示一次模块的新位置；全新安装不打扰。
- 主页的站源切换面板新增「XBPQ」分组：在「自定义XBPQ」里添加的源自成一类，模块安装的源仍按短剧类 / 视频类 / 黄果类 / 成人类显示；本机没加过自定义XBPQ 源时这一组不出现。

## 2.1.0+124

站源按类目分组显示，并兼容 guoappcheng / guoappjqk 两家商店的模块写法。

- 站源分组：模块清单的 `category`（短剧/视频/成人）与 `family` 会映射成「短剧类 / 视频类 / 黄果类 / 成人类」，发现页的站源菜单、设置 › 站源 的开关列表按类目分段，模块详情里也会标出分组；只有一个类目时不画分段标题，外观与之前一致。黄果类成员（黄果 AI / 旧版 / 视频、黄豆、野果、剧果）按站源标识恒定归黄果类，与 guoappcheng 的站源表同口径。
- 修复读取 guoappcheng 商店时提示「未知的模块能力 catalog」：清单里的 `catalog` / `detail` / `media`（对应目录、详情、播放）按已知能力放行，模块可以正常安装。
- 兼容 guoappjqk 商店：索引条目支持 `path`（模块文件在仓库子目录里）与 `fullboys-v0.1.0` 这类带模块前缀的标签；索引没写 `format` 时按第 1 版处理（guoappcheng 商店的写法）。
- 模块索引改为并发读取：同一个 GitHub 仓库的 `index.json` 走 jsDelivr、fastly 与 raw 三处一起取，同一模块按版本取最新；三处都失败才用 `api.github.com` 兜底，再不行才回退内置官方仓库。原有的官方商店地址照旧可用。
- 下载 `manifest.json` / `main.js` 时同样按 jsDelivr → fastly → raw 依次尝试并核对 sha256，任一镜像抽风不影响安装。

## 2.1.0+123

在线仓库可自定义：输入应用商店的 index.json 地址即可更换商店并安装模块。

- 「在线仓库」页新增仓库管理：可新增、编辑、删除仓库（仓库名 + index.json 地址），点击圆点切换当前启用的仓库；切换后商店列表按新地址加载。
- 核心从当前启用仓库读取模块索引，仍保留内置官方镜像作为兜底，自定义仓库不可用时自动回退。
- 仓库配置保存在应用数据目录的 module-repositories.json，与模块安装包相互独立；仓库配置不随模块导出，模块导入导出不受影响。
- App 端与本地服务版同步；本地服务版新增 /api/modules/repositories 读写接口。

## 2.1.0+122

修复站源模块的导出与合集导入：导出包能被本程序重新导入，导入合集时可勾选要装的模块。

- 导出改为每个模块单独打成一个子 zip 放进合集，导入端可逐个识别安装；同时兼容早期「每个模块一个子目录」的旧导出包。
- 导入合集包时先展开预览，可逐项勾选要安装的模块，默认全选，支持全选/全不选；只安装勾选的，未勾选的跳过。
- App 端与本地服务版同步；本地服务版新增「准备 / 按勾选安装」两步接口。

## 2.1.0+121

模块的导入导出支持批量操作，App 端与本地服务版同步。

- 「手动」里的「选择本地文件」支持多选，一次可装多个模块。
- 支持合集包：一个 zip 里装着多个子模块 zip 时会被自动展开，逐个安装。
- 「输入下载地址」支持一次填多个地址（每行一个），也支持合集包。
- 新增「导出模块」：可导出单个、多个或全部已安装模块，导出的 zip 能直接重新导入。
- 新增「恢复默认模块」：删除全部已安装模块，只保留安装包内置的站源。
- 电视端的模块导入对话框支持滚动与遥控器操作，长列表不再无法翻看。

## 2.1.0+120

参考 GoMovie 内置站源：安装包内置 14 个站源模块，其中 9 个限制级模块默认关闭。

- 内置站源：笔盒、帝果、鬼片、Hanime1、韩小圈、黑桃、红果、黄果视频、黄果 AI、剧果、爱看机器人、禁果短剧、青空、野果。
- 五个安装包都内置站源：Android、Windows、iOS、macOS 与本地服务版。
- 限制级站源（笔盒、帝果、Hanime1、黑桃、黄果视频、黄果 AI、剧果、禁果短剧、野果）默认关闭，可在 设置 › 站源 里开启，开启后保持用户选择。
- 内置模块随安装包升级，用户卸载过的不会自动装回。

## 2.1.0+119

从 guoappxpx 2.0.2+114 移植老板键、后台播放、模块排序与键盘翻页，保留本项目的投屏、去广告、自定义源与本地服务版。

- Windows 和 macOS 新增老板键：在 设置 › 播放 里录制快捷键，在任何程序里按下即可隐藏或恢复窗口，隐藏时暂停播放（#180，macOS 为开发快照，需在 macOS 上实测）。
- 新增后台播放：在 设置 › 播放 里打开后，离开应用、锁屏或最小化时继续播放并自动连播，可在通知栏、锁屏、耳机、键盘媒体键和系统媒体控件上暂停、切集和拖动进度；老板键隐藏时仍然暂停（iOS、macOS 为开发快照，需在对应平台实测）。
- 管理员可在 模块 › 已安装 里长按拖动卡片调整站源顺序，站源选择和各页筛选按此排列，随备份保存；更新模块后不再排到末尾（#186）。
- 非电视界面可用键盘 PageUp / PageDown 翻页滚动列表和页面，播放页仍为切换上下集（#196）。

## 2.1.0+118

- 播放器可以显示并切换「线路」：核心新增 `selectRoute` 动作，按线路下标直接换线（不再只能一条条往下试），换线时先存进度、从当前位置续播，失败会提示换一条。
  - Android / 平板 / iOS：播放设置里多出「线路 1/2/3…」一排选项，只在当前集有多条线路时出现。
  - Windows、平板与窗口模式：播放器底栏多一个「线路 N」按钮，弹出可滚动列表直接点选。
  - 电视模式：播放器底栏多一个「线路」按钮，遥控器上下键在列表里选，条目多了列表自身滚动。
- 修复播放器左右竖滑调节失效：竖屏播放页此前完全没有接手势（整页被「上下滑切集」的 PageView 占着），横屏全屏虽接了但设置项一关就彻底没了。现在竖屏播放页在画面左右两侧各留一条窄边，左侧竖滑调亮度、右侧竖滑调音量（中间区域照旧上下滑切集），横屏仍是左半屏亮度、右半屏音量；两侧窄边上的点按与长按（暂停、长按倍速）照常穿透，不受影响。
- iOS 的亮度能力放行（AppDelegate 本来就有 `UIScreen.brightness` 实现），iPad / iPhone 上左侧竖滑不再被当成「不支持」直接放弃。

## 2.1.0+117

从 guoappxpx 2.0.2+114 移植竖屏播放与平台解码相关改动（保留本项目的投屏、去广告、自定义源与本地服务版）。

- 竖屏看横屏剧时，简介下方可直接切换多季，切换后从该季上次看到的位置继续；选集菜单顶部新增选季入口，选集 / 选季来回切换时压暗不再闪一下。切到别的季会保留本季播放进度再取新季的续播点。
- 播放器上拉菜单改为紧凑布局（高度按内容收缩、顶部留白减小），换菜单时不再整块跳动。
- 手机上点开剧集直接进播放，返回直接回列表；只有打开失败时才回落到详情页。
- 已缓存的封面直接显示，不再先闪一帧占位图。
- 播放器锁定后锁图标同时出现在画面左右两侧中部，横屏、竖屏、平板全屏都能就近解锁。
- Android 解码方式新增「硬解（修正偏蓝）」：给把色度平面弄反、画面整体偏蓝的海思等设备用，靠 `vf=lavfi=[swapuv]` 交换 U/V 平面修正（#144，需在海思电视上实测）。
- Windows 升级到 2026-11-11 的 libmpv，视频改为 D3D11 直接渲染（`hwdec=d3d11va`，不再拷回内存），移除 ANGLE 依赖与其余 6 个随包 DLL；libmpv 与 Vulkan loader 依旧从仓库的依赖镜像（GitHub Release `windows-native-deps`）按 SHA-256 校验下载。
- 修复 Windows 版启动弹出「找不到 vulkan-1.dll」：libmpv 自 2026-08 起的构建把 Vulkan loader 写进了导入表，缺少 `vulkan-1.dll` 时 `libmpv-2.dll` 直接加载失败；以前这个 DLL 是随 ANGLE 一起发的，去掉 ANGLE 后就断了。现在单独随包带上 `vulkan-1.dll`（旧显卡驱动、微软基本显示驱动不提供它）。
- 首页右上角站源面板：「管理站源」从面板底部移到标题栏右上角，不再压在系统返回手势 / 安卓导航条上方而误触；手机显示图标（长按有提示），平板 / 窗口 / 电视带文字。
- 修复自定义源在详情页、播放页、搜索结果副标题、追剧 / 历史标签里把 `custom:3f2a…` 当站源名显示：自定义源不在核心的注册源表里，`SourceSite.byId` 只能退化成用 id 当名字；现在本机加载 / 同步自定义源时把显示名注册进内存表，四处都显示真实源名。
- 修复搜索页站源栏把页面撑满、结果区被挤成 0 高度而「整页不能上下滑」：站源栏原来用 `Wrap`，源一多就换行往上长；改成固定一行横向滚动，高度不再随源数量增长。
- Android 解码器在 texture 尺寸未就绪（`vid` 为 0）或尚未开始播放时不再无谓 seek，避免个别设备起播卡顿。

## 2.1.0+116

- 修复首页偶发「追剧 / 历史 / 我的」一片空白：同步代码时删掉了 `IndexedStack` 里给未访问标签留的空占位，而栈仍按枚举序号取子项；听书没进树时后面三个标签的位置全部错位（我的还会越界），于是切过去只看到透明页或什么都没有。占位已恢复，并补回归测试锁住四个标签的对齐关系。
- 修复自定义 XBPQ / MacCMS 源点开就报「当前版本不包含此站源」：核心侧早已按 `custom:` 前缀放行，但 Dart 的可用性判定仍只认核心注册源列表（该列表不含自定义源），请求还没发出就被拦下。现在可用性判定、仓库授权与站源显示开关三处都显式放行自定义源，追剧 / 历史里的自定义源也不再被误报为缺失站源。

## 2.1.0+115

- 移除红果听书书源：听书页只保留番茄畅听，进入即显示番茄榜单，顶部不再有书源切换入口；相关代码（Dart / Go / 网页端）已彻底删除，红果短剧不受影响。
- 修复发现页无站源时的提示：两个空态都加上「前往站源」按钮，点击打开「我的 › 站源与自定义源」，同时修正了过时的「模块」叫法。
- 修复导入的自定义源（MacCMS / XBPQ 规则）加载报「请选择有效站源」：核心的目录、分类、详情入口重写后只认内置 provider，自定义源不在这张表里；改为走含自定义源分支的取数逻辑，分季与联想词对自定义源优雅降级。
- 修复自定义源播放报「unsupported provider source: custom:…」：取流入口同样被简化成只认 provider，导致 XBPQ 源走不到专用取流分支；恢复「内置 provider → 短剧 / 自定义源 → 通用直连」三级分发。
- 修复本地服务版「清理缓存」报「不支持的应用操作」与统计不显示：网页发的 `cacheInfo` 动作核心缺失、`clearCache` 返回值被改成布尔；补齐动作并恢复清理前后的字节统计。
- 修复 Windows 构建失败（`This expression has type 'void'`）：删除红果分页逻辑后翻页方法改为同步，调用处仍套着 `unawaited`。
- 发布流程支持同一版本重复发布：去掉「版本已发布过」的前置拦截，发布时先删同名 Release / Tag 再用本次产物重建（覆盖重发会丢失原 Release 的评论与下载计数）。

## 2.1.0+114

从 guoappxp 移植听书、直播、站源管理与自定义源、去广告、竖屏简介选项卡、跨源搜索与投屏，并合入 guoappxpx 的最新稳定性更新。

- 新增听书页：红果听书与番茄畅听两个书源，支持频道浏览、搜索、章节正文与在线播放，含睡眠定时、倍速与下载（开发快照，需在真机实测播放与切章）。
- 新增直播：斗鱼、哔哩哔哩、虎牙、秀果四个直播源，支持分类、频道列表、线路切换与手势调节亮度音量（开发快照，需在真机实测各源取流）。
- 「我的」页原「模块」入口改为「站源」，内含「站源与自定义源」和「模块」两页：前者管站源开关与自定义源，自定义源支持新增、编辑、删除、导入导出、恢复默认，还能输入网址自动反推 XBPQ 规则；后者就是原来的模块管理，并支持批量安装（开发快照，需实测导入导出与自动识别）。
- 「站源」入口、站源开关、自定义源与模块都改为所有用户可用，不再限制管理员：这些内容都存在本机、谁用谁配。
- 新增去广告：剔除 m3u8 播放列表里插播的广告分片，可在设置 › 播放中开关；整段贴片无法与正片区分，不做处理。
- 竖屏播放器底部面板改为「选集 · 简介」双页签，简介页显示标题、评分信息与完整简介。
- 搜索页新增「全部源」：并发搜索所有已开启的站源，结果边搜边出，同一部剧在多个源时标出「另 N 源」，可在详情页切换播放源。
- 投屏改为 guoappxp 的实现：优先把站源原始地址直连电视（投屏后可退出应用），直连不可用时自动退回经手机转发；支持投屏中暂停、继续、拖动与切集。
- 移除首次启动的免责声明页。
- 出包改为按平台勾选：默认只出 Android、Windows 与本地服务版；macOS 和 iOS 需要在触发构建时手动勾选。
- 新增本地服务版（单文件可执行程序，内置网页前端），听书、直播、站源与自定义源、跨源搜索、去广告在网页端同样可用。
- 合入上游稳定性更新：修复播放停滞与跳转不生效时的自动恢复、暂停后恢复无声、暂停过久仍预开下一集导致占用带宽、网速显示抖动，新增播放器锁定（开发快照，需实测长时间播放与锁定交互）。
- 备份导出与恢复包含站源开关和已安装模块，恢复后提示安装缺失模块。
- 去掉更新检测：设置里的「检查更新」与「启动时检查更新」一并移除，应用不再联网查询版本。
- 去掉匿名使用统计：不再发送随机编号、版本号、平台与所属版本。
- 安卓包名改为 `com.guoguo.app`，避免与其他应用冲突；包名变化后安卓端需要卸载旧版再安装。
- 本地服务版并入小果影视：只出一个 Windows 包 `*-web-windows-amd64.zip`，不再分「红果鉴 / 真果鉴」，也不内置站源（在站源页的模块商店安装），去掉番茄源与番茄引擎；包内已带 ffmpeg，解压后双击 `start.bat` 即用。
- Windows 端顶部搜索框改成搜索按钮，与手机 / 电视端一致：点开进搜索页再输入。
- 搜索页把「全部源」单个开关换成一排站源按钮：逐个勾选要搜的站源，「全部源」一键全选，勾多个源时并发搜索并去重（至少保留一个，不会勾空）。
- 修复多源搜索的两个症状：核心的搜索会话表 `searches` 此前没有初始化，第一次搜索就在 nil map 上赋值 panic（Windows / Android 端表现为「本地核心处理失败」）；而这个赋值发生在搜索锁持有期间，panic 时没人解锁，那把锁会永久留在原处，**之后每一次搜索都卡死**（本地服务版的「全部源」表现为一直停在「正在联系各站源」）。现在按同类字段的写法补上按需初始化，并把这段锁改用闭包收口，保证两个问题不会再次同时发生。
- 搜索页的站源勾选条改为流式换行：站源多时（模块商店装完十几个）横排会被挤出屏幕，得先横向滑动才能点到，现在自动换行、都在视野里。
- 修复自定义源（MacCMS 站点 / XBPQ 规则）「站源名能显示、一点就报当前版本不包含此站源」：核心对自定义源的四处处理被上一次「同步代码」一起删掉了——可用性判定不认自定义源、剧集 ID 没按第二个冒号拆（会被切成 `source="custom"`）、catalog 只认 provider 注册表、分类校验把路径式分类当非法。四处按原实现恢复。
- 恢复「模块源不参与用户级源权限判定」：站源模块和自定义源一样属于「谁用谁配」的本机内容，装上就属于这台设备，所有用户都能在自己的源列表里看到、各自决定要不要显示。此前「同步代码」把这条旁路删掉了，非管理员用户在装模块之前建的档就看不到后来装的模块源（管理员不受影响）。核心的站源列表新增 `module` 标记供 App 识别；配套修掉 `installModule` / `uninstallModule` 持锁调用 `sourceList()` 造成的死锁。
- 修复本地服务版的站源名残留旧的「xx模块」叫法：服务端曾在名字后硬编码「（模块）」，源显示列表又按标记追加一次，于是显示成「红果（模块）（模块）」；模块 id 命中静态表（模块商店里的 hongguo、ikanbot 之类就是照这些 id 命名的）时，同一个源还会列出两条、并被误标成「内置」。现在名字一律用静态表里的规范名、表里没有的才用模块声明的名字，同一个 id 只出现一条，模块源不再标成内置——与 App 端的站源页保持一致。
- 本地服务版模块页新增「安装全部站源（N）」：一次把商店里还没装或有新版的模块逐个装上，与 App 端的同名功能一致（先确认再装，串行安装，个别失败不影响其余并在结束时列出是哪个模块）。
- 修复本地服务版装了模块后，模块提供的站源在「站源列表」和「源显示」里都不出现：一是核心的 `sourceStatus` 动作被上一次「同步代码」删掉了，服务端用它判断站源是否可用，于是所有非自定义源一律被判成不可用；二是服务端按核心根本不存在的 `sourceId` 字段取模块站源（实际站源 ID 就是模块标识本身）。两处都已恢复。
- 修复自定义源（MacCMS 站点 / XBPQ 规则）导入后在站源列表里看不见：源是否可用原先一律拿核心的注册源列表去卡，而自定义源不在那张表里，于是永远通不过，源栏、搜索、追剧里都没有它；现在自定义源只看自己的显示开关，不再受用户级源权限与核心源列表的限制。
- 首页站源面板的「管理站源」原来只跳模块页，自定义源从那里进不去；改为跳站源页，页签为「站源与自定义源 / 模块」。
- 删掉 Cloudflare Worker（`worker/`）：它就是已移除的「检查更新」与「匿名使用统计」的服务端，客户端不再请求，再留着整套 D1 表与每小时定时任务是纯死代码；README 与 DEVELOPMENT 里对应的说明一并删除。注意：Cloudflare 上已部署的 Worker 和 D1 库不会因为删代码而下线，需要去 Cloudflare 后台手动删除。
- 修复本地服务版启动即报「本地核心初始化失败：应用缓存目录无效」进不去的问题：初始化时补传缓存目录（数据目录下的 `cache`）。
- 本地服务版不再带内置站源，数据目录相应从 `hongguojian-data` 变为 `guoapp-data`，旧目录不自动迁移，需要保留记录的话手动改个名即可。

每个版本一节，标题为 `pubspec.yaml` 中的完整版本号。发布工作流会把对应一节写入 GitHub Release 说明。

## 2.0.1+113

- 修复红果取流失败，适配新的播放器接口与 v5 签名（#165，开发快照，需在客户端实测播放、切集和下载）。
- 红果站源公开，上架在线仓库，同时继续内置；内置模块在线仓库也有时两处都列出，可从在线仓库安装和更新（开发快照，需在模块页实测）。
- 修复 macOS 安装包无法打开文件选择器（导入本地站源、恢复备份等报 ENTITLEMENT_NOT_FOUND）：出包重签名时保留文件访问权限（开发快照，需在 macOS 上用新安装包实测）。
- 底栏移除「模块」，入口移到「我的」页；「我的」页的下载卡片改为与设置相同的入口。
- 模块页改为已安装、在线仓库、内置、手动四个标签页，每个模块单独一张卡片，站源开关和青空登录移到已安装模块的卡片上，在线仓库和内置只列未安装的模块。
- 移除设置里的站源分组（站源管理、站源账号、目录请求间隔），站源请求默认不再额外间隔。
- 修复模块声明的浏览器指纹从未生效，Hanime1、MissAV 等站源在部分网络下开屏即 403。
- 设置里的「目录与空间」移出下载，改为与下载并列的「存储」分组。
- 存储页新增清理缓存和删除全部数据，删除全部数据需要管理员，完成后退出应用；存储总用量计入缓存。
- Windows 限制只能运行一个实例，重复打开时切到已有窗口（#116）。
- 桌面端播放页在画面上滚动鼠标滚轮调节音量，右键切换宽屏（#134）。
- 投屏搜索兼容更多老电视和盒子：同时按渲染器、根设备和全部设备搜索，放宽搜索响应解析，支持 GBK 编码的设备描述（#135，开发快照，需用老设备实测）。
- 电视详情页重新设计：上方海报、信息和按钮，下方季、区间和 10 列选集网格，区间内按行滚动，长按方向键加速移动，修复选集显示不全（#137）。

## 2.0.0+112

### 升级说明

- 全站源版可直接覆盖安装，数据保留。
- 红果鉴用户：先在 设置 › 诊断 › 导出备份，卸载后安装小果影视，再从 恢复备份 导入。
- 除红果外的站源需在「模块」页的模块商店安装，追剧、记录和下载会在装回对应站源后恢复。

### 更新内容

- 可以从数据目录的 `modules` 文件夹加载 JS 站源模块，附带一个只有假数据的示例模块。
- 站源改为运行时加载的模块，除内置的红果外不再随安装包提供。
- 出包脚本去掉 `--sources`，删除示例 Go 站源 `native/sources_example`。
- Go 核心改用 Go 1.26 编译。
- 红果改写成 JS 模块，红果听书并入红果：分类里新增「听书」「小说」，搜索结果同时包含听书；旧版红果听书的追剧、记录和下载无法沿用。
- 模块可提供搜索联想、推荐、弹幕、设备、榜单、分季、封面和补充元数据，宿主接口新增限流预约、共享缓存、HTML 解析、大整数保真和常用加密。
- 新增模块管理：从 zip 文件或地址安装、更新、卸载站源模块，安装前列出可访问的域名和功能，不用重启即可生效。
- 没有安装站源时，发现页提示去模块管理安装；追剧、观看记录和下载里来自未安装站源的内容保留并提示安装。
- 推荐、搜索联想、弹幕和设备注册按站源能力启用，不再只认红果。
- 修复卸载站源后，开放了该站源的本地用户配置被判为无效而无法进入应用。
- 「站源账号」改为装了青空才显示，不再要求装有两个以上站源，没装青空时也不再列出青空。
- MissAV、黑桃、剧果、禁果短剧、帝果改写成 JS 模块。
- 去掉站源的「默认关闭」，新装的站源默认打开；在模块管理里重新安装之前关掉的站源也会打开，更新模块不改变开关。
- 模块宿主新增相对地址解析，请求可把指定错误状态码当作正常响应，请求失败时附带状态码和响应体，报错里的站源名改用模块名称。
- 笔盒、野果、黄果视频、黄果 AI 改写成 JS 模块。
- 黄豆、禁果、黄果旧版不再提供。
- 模块宿主新增 AES-CBC 解密、AES-GCM、ECDH P-256 和 HKDF，请求可改用普通连接、可附带域名轮换的候选地址，模块可读取当前优选的域名，并可为指定路径的媒体请求附加播放凭证。
- 模块管理新增模块商店：列出 guoapp-modules 索引里的模块，一键安装或更新，从 GitHub 或 jsDelivr 下载并校验文件；未安装站源的追剧、记录和下载会标在对应模块上。
- 模块管理从设置移到底栏（平板、电脑为侧栏）的「模块」页，仅管理员可见；首屏只列已装模块，商店和内置模块分别从入口进入，内置模块卸载后可在其中装回。
- 红果鉴与全站源版合并为一个应用：中文名「小果影视」，英文名 GuoApp，安装包和 Windows 程序改以 `guoapp` 命名；沿用全站源版的包名和签名，全站源版可直接覆盖升级，红果鉴需改装并用导出 / 导入迁移数据。
- 安装包内置红果模块：首次启动自动安装，内置版本更高时自动升级，卸载后不再自动装回，可在模块商店里重新安装；红果不再上架在线商店。
- 使用条款新增站源模块一条，升级后需重新确认；确认方式由输入确认语改为逐条勾选，等待时间由 30 秒缩短为 15 秒。
- README 去掉站源一节。
- 模块描述文件新增必填的 `adult` 字段，声明是否为限制级；模块页、商店和安装确认里标出限制级模块。
- 「开屏自动模糊封面」改为可选关闭、仅限制级、全部；新增「模糊所有界面的封面」（默认开），眼睛按钮的模糊状态同步到搜索、追剧、历史、详情和下载等界面。
- 已下载剧集页顶栏新增「详情」，可打开该剧的详情页；「补齐缺集」移入编辑模式（#147）。
- 尝试修复 Windows 退出播放页几秒后闪退（#116）：关闭播放器前先释放视频画面输出（开发快照，需在 Windows 上长时间播放后退出实测）。

## 1.0.11+111

### JS 迁移通知

站源将改为可自行安装和卸载的 JS 模块，之后的版本不再内置站源。迁移期间不对用户数据做担保，数据可能在版本更新时丢失，请提前导出备份。

### 更新内容

- 封面、剧库和榜单缓存移到各平台专用的缓存目录（Windows 为 `%LOCALAPPDATA%\<包名>`，便携版为 `userdata\cache`），升级后自动迁移；Android 上系统「清除缓存」可释放这部分空间，设置、记录、下载和红果设备不受影响。
- Windows 安装包卸载时总是删除缓存目录。
- MissAV 的请求改用浏览器指纹，减少被站点要求浏览器验证而报 HTTP 403 的情况（开发快照，需在出现该报错的网络上实测）。

## 1.0.10+110

- 新增投屏（#120）：手机在 播放设置 › 投屏，平板和电脑点播放条的投屏按钮，搜索同一 Wi-Fi 下支持 DLNA 的电视或盒子，从当前进度接着播这一集。投屏页可暂停、拖动进度、切换上下集，播完自动下一集并记录观看进度；结束投屏后本机回到电视播到的位置。视频要经本机转给电视，安卓可以切到后台或熄屏，但不能划掉应用；已下载的剧集投屏时改用在线地址；iOS 暂不支持；Windows 首次投屏时系统防火墙可能询问是否允许联网，需要允许。
- 红果、红果听书的加密视频也能投屏：由本机边转边解密，电视收到的是普通 MP4。红果部分清晰度是 H.265，听书的音频是 Opus，电视不支持这些编码时放不出来。
- 弹幕设置新增「滚动速度」（#115）：0.5x 到 2.0x 可调，默认 1.0x，调慢后同屏弹幕停留更久。
- 竖屏播放页按住画面右侧 1/5 也能 2 倍速播放（#130），和左侧对称；按住后下滑超过屏幕高度 1/3 再松手即可锁定或取消锁定，不必滑到底部。
- 导出到 Movies 的分集文件名带上剧名（#121），如「剧名 第07集.mp4」，和合并视频的命名一致；之前导出的「第07集.mp4」不会改名，再次导出同一集会多出一份。
- 修复发现页横幅的「继续第 N 集」「立即观看」按钮只打开详情页（#132）：现在直接进入播放页，从上次看到的位置继续，加载剧集时显示黑底加载圈；返回后停在详情页。
- 修复电视详情页有「系列多季」时，选集最左、最右一列的焦点框被切掉一边。
- 电脑上详情页的「系列多季」改为一条入口：显示共几季和当前所在的季，点击后在下方展开面板，各季平铺显示，点选即切换；之前的横排在电脑上没法用鼠标左右滑动。
- 详情页「系列多季」卡片出现得更快：多季列表和剧集详情同时请求；红果各季信息改为一次批量取回，不再逐季请求详情并抓网页补上线日期，10 季的系列实测从约 2.5 秒降到约 0.15 秒。
- 设置 › 播放 新增「长按倍速」：按住画面临时加速时用的倍速，1.5x 到 4.0x 可选，默认 2.0x；竖屏锁定倍速、电视和键盘长按快进也用这个值。
- 降低带弹幕播放的耗电（#133）：120Hz 及以上的屏幕上弹幕改为隔帧刷新，屏上没有弹幕时停止刷新。
- 播放调试日记新增 `[Video]` 行，记录实际使用的解码方式、视频输出、编码、帧率和像素格式（#133）。
- 新增站源 MissAV（默认关闭）：最新列表、分类、搜索、详情与播放，一条视频一个正片分集，清晰度按 360p/480p/720p 自动选择。

## 1.0.9+109

- 设置 › 播放 新增「横屏视频也使用竖屏样式」，默认关闭（#122）：竖屏观看横屏视频时画面居中，上下滑动切集、底部选集，选集条右边的全屏按钮进入横屏全屏；打开后转动手机不再自动全屏。
- 设置 › 外观 新增「在主页显示模糊封面按钮」和「开屏自动模糊封面」（#125）：发现页站源按钮左边的眼睛按钮可模糊或恢复发现页封面，电视不支持。
- Windows 和 macOS 设置 › 播放 新增「窗口置顶」，默认关闭（#113）；独占全屏的游戏盖不住，需把游戏改成无边框窗口（macOS 上为开发快照，未在 Mac 上验证）。
- 电脑播放页新增 Page Up / Page Down 切换上一集、下一集（#118，macOS 上为开发快照，未在 Mac 上验证）。
- 倍速新增 1.1x 一档（#127）。
- 电视详情页的「系列多季」可用遥控器切换：在选集第一行或分组按钮上按上键进入，左右换季，确认键切换，下键回到选集（#119）。
- 电视播放页播控右上角显示网速和时间，可在 设置 › 播放 分别关闭（#119）。
- 横屏视频全屏播放时，右上角「播放设置」面板可调倍速、清晰度、画面比例、定时停止和弹幕，和竖持时一致。
- 横屏视频的竖屏播放页，「简介」和「选集」可左右滑动切换。
- 修复电视上播放和发现页「继续观看」不同的剧时遥控器焦点被发现页抢走，按确认键会在播放页上面再打开一个详情页。
- 修复平板、电脑横屏未全屏播放时窗口较窄、播放条按钮放不下：按画面宽度依次收起次要按钮，进入全屏或宽屏后恢复。
- 修复手机和平板布局下切换发现页分类、详情页分组或下载管理标签时，内容可能停在半透明状态且点不动。
- 修复红果榜单里的剧都显示「共 3 集」或「共 5 集」。
- 修复拿不到总时长的视频正常播完后反复自动恢复。
- 清晰度标签更准确：HLS 视频按画面短边计算，竖屏 720×1280 不再标成 1280P（已下载的旧记录不变）；本地视频显示实际清晰度，不再一律写「本地原画」。
- 历史、收藏、追剧和设置文件读取时遇到系统报错（被占用、没有权限、存储暂时不可用），不再当成文件损坏改名并按空记录继续，改为锁定访问、保留原文件，稍后「重新读取」即可恢复。
- 站点单次返回 403 不再让同一域名的全部请求暂停 1 分钟，连续 3 次才暂停；红果设备注册遇到 5xx 或网关错误页时不再暂停注册 10 分钟。
- 一批报错改为显示实际原因，不再把猜测当成结论，原始报错写进日记：涉及检查更新、播放自动恢复、下载、迁移下载目录、榜单刷新、本地核心加载、系统代理状态和各站源的取流、权限提示。其中手动检查更新在没配置更新服务器或版本信息无效时，不再显示「已是最新版本」。
- 红果听书只给已确认含义的类型打「真人录音」「AI 朗读」标签。

## 1.0.8+108

- 新增站源「红果听书」（#78）：红果同一后端的听书、小说频道，可浏览、搜索、看目录并逐章下载有声书，每章是 MP4 容器里的音频。有主播录制的有声书直接播放真人录音，纯文字小说用免费 AI 音色朗读，都不需要登录，详情页标签会注明「真人录音」或「AI 朗读」。
- 红果系列剧（#62）：详情页选集上方新增「系列多季」卡片条，显示各季集数或观看进度和上线日期，点击切换；本季播完自动接下一季第 1 集。季列表取自红果官方系列剧数据，同名的不同剧不会混在一起。
- 设置 › 外观 新增「纯黑深色模式」，适合 OLED 屏幕，默认关闭（#90）。
- 全屏播放显示网速和时间（#50）：手机横屏在电量旁显示下载速度，平板、电脑在右上角显示网速和时间；设置 › 播放 可分别关闭。
- 定时停止（#106）：手机播放设置面板和平板、电脑播放条的月亮按钮可选「播完本集」或 15/30/60/90 分钟后暂停。暂不支持后台播放。
- 下载管理「已下载」点「编辑」可多选整部剧批量删除（#109）。
- Windows 便携版程序旁有 `userdata` 文件夹时，设置、记录、缓存、日志和默认下载都存到这里，便携 ZIP 自带该文件夹；旧便携版数据可先备份再在新版恢复（#92）。
- 手机和平板横屏全屏可上下滑动切集（#87、#107）：设置 › 播放 开启「上下滑动切换剧集」，需先关闭「滑动调节亮度/音量」，默认关闭。
- 设置 › 播放 新增「横屏底部进度线」开关，默认开启（#110）。
- 手机底部导航和平板、电脑侧边栏新增「历史」（#64、#91），可在 设置 › 外观 关闭，电视不变。
- 设置 › 弹幕 新增「显示弹幕」总开关，与播放页开关同步（#108）。
- 播放新增「画面比例」：自动、拉伸、裁切、等宽、等高、原始、4:3、16:9（4 和 16 指长边，竖屏视频即按 3:4、9:16 显示），全局记住。手机在播放设置面板选择，横屏全屏、平板和电脑在播放条的比例按钮选择，电视在播放条「比例」选择；弹幕区域跟随画面。手机竖屏双指张开、捏合改为在「裁切」和「自动」之间切换。
- 发现页再点一下当前分类标签可回到顶部（#55）。
- 迁移下载目录后旧目录有文件被占用删不掉时，弹窗提示残留位置，不再悄悄留在原盘占空间；修复迁移或恢复默认目录失败时没有任何提示（#111）。
- 便于社区参与开发：新增只返回假数据的示例站源，没有站源仓库时出包脚本自动使用；`--sources` 可多次指定接入多个站源模块；新增 `CONTRIBUTING.md` 和站源接口文档，站源模块需声明适配的接口版本，不兼容时直接编译失败。官方发布包仍只接入官方站源（示例站源版已在 Android 实机验证）。
- 修复红果个别剧集在部分设备上提示「红果 App 未返回兼容的媒体」：少数设备只会拿到播放器不支持的 H.266 编码，现在自动换用辅助设备取流，拿到兼容的 H.265 线路。
- 修复部分电视盒和网络下红果提示「设备注册失败」（#114）：路由器或系统的去广告规则把注册域名解析到 0.0.0.0 时，自动改用 DoH 解析出的真实地址重连；系统 DNS 直接报域名不存在时同样处理，设置了代理时不受影响。
- 修复黄果 AI 无法播放（#103）：适配站点 11 月 9 日改版后的加密取流方式，会话失效自动重建。
- 修复 iPhone / iPad 开启「预开下一集」后连播会卡在新一集开头（#94）：换集时等上一集完全关闭再播放（开发快照，已在 iPhone 实机验证，iPad 待验证）。
- 修复手机竖屏自动连播时已隐藏的播控重新出现（#89），以及从底部系统手势区上滑回主屏时误切下一集（#96）。
- 修复 Windows / macOS 竖屏显示器上全屏立刻退出（#95）；窗口被拖成竖长形时 F11 和回车也能进入全屏。
- 尝试修复 Intel Mac 主界面和视频花屏（#100）：Intel Mac 改用 Skia 渲染（开发快照，未实机验证，需等反馈的用户确认）。
- 播放调试日记记录应用前后台切换和因不可见而暂停的时刻，用于排查小窗盖住画面时暂停（#93）。

## 1.0.7+107

- 真果鉴新增站源「笔盒」（beabox.cc）：默认关闭，可在站源管理中打开。站点地址经常更换，当前域名失效时应用会从发布页自动发现可用域名，并记住上次可用的线路，重启后直接使用；「全部」列出最新视频，分类取站点的热门标签，支持翻页、详情、分集和在线搜索，需要解析的线路会自动向站点接口换取播放地址。
- Windows 新增安装包 `*-windows-x64-setup.exe`：双击安装，默认装到当前用户（`%LOCALAPPDATA%\Programs\<包名>`，如红果鉴为 `com.guoapp.phoenix`），不需要管理员权限，安装时也可选择为所有用户安装；可选创建桌面快捷方式，开始菜单自动添加入口，可在系统「应用」里卸载。红果鉴和全站源版可同时安装，覆盖安装即升级，应用运行时安装或卸载，会提示先关闭应用再继续。卸载时可勾选「同时清除本地数据」，一并删除设置、追剧、收藏、缓存和默认目录中的下载，默认不勾选、全部保留；自选的下载目录和「文档\合并视频」不受影响。原来的 zip 便携版继续提供。
- 修复 Android 手机、平板和电视上按返回键（物理键、三键导航、侧滑手势和遥控器返回键）会一次退回两级甚至多级：例如在搜索结果里点进详情后按返回，会直接回到首页；在设置里从分组页返回，会越过设置根页。现在每按一次只退一层，桌面上按 Esc 不受影响。
- 修复电视上自动连播下一集时，已经隐藏的播控会重新弹出来（#83）：现在换集时播控保持隐藏，只有手动暂停或最后一集播完时才显示。
- 降低 Windows 播放时的显卡占用（#81）：原来不管窗口多大，视频都按原始分辨率（如 1080×1920）渲染再缩小显示，现在按画面实际显示的大小渲染，最大不超过原始分辨率。小窗和普通窗口播放时显卡占用更低，在核显上实测小窗播放的显卡占用降低约两成；最大化或全屏时，画面通常已不小于原始分辨率，占用基本不变。调整窗口大小后约 0.3 秒画面会按新尺寸重新渲染。
- 降低带弹幕播放时的耗电：弹幕改为共用一个计时器、在绘制时直接移动位置，不再每帧重建界面。Android 手机实测竖屏开弹幕播放时主线程占用从约 27% 降到约 20%，每帧界面耗时减半（开发快照，已在 Android 手机、电视显示模式和 Windows 实机验证，iOS 和 macOS 待验证）。
- 播控隐藏后，进度条和时间不再跟着播放进度刷新。Android 手机实测关弹幕竖屏播放时，画面刷新从约 42 帧/秒降到与视频一致的约 30 帧/秒，主线程占用从约 14% 降到约 9%。手机竖屏、横屏、平板和桌面播放页、电视播放页同步调整（开发快照，已在 Android 手机、电视显示模式和 Windows 实机验证，iOS 和 macOS 待验证）。
- 消除播放时每 5 秒一次的短暂卡顿：播放中定时保存进度时只写入记录，不再让被播放页盖住的首页、详情页和历史页整体重绘；换集、暂停、退出播放时照常刷新。原来每次要重绘约 2600 个控件，实测耗时 15～26 毫秒，弹幕会顿一下。
- 下载记录多时降低后台开销：下载列表没有变化时，不再每 2 秒重新传输、解析全部下载记录，记录越多效果越明显。
- 亮色主题下，播放页不再在每次刷新时重新生成深色配色。
- 修复 Android 侧滑返回没有预览：引入页面切换动效后，系统返回手势只能在松手后直接跳回上一页。现在从详情、搜索、观看记录、播放等页面侧滑返回时，页面跟着手指缩小、平移并露出上一页，松手后继续缩小淡出，拖回边缘则回弹；页面打开动画还没播完时也能侧滑返回。按返回键和点左上角返回仍是原来的淡出缩放（已在 Android 16 手机实机验证）。
- 手机和平板新增手势（开发快照，已在 Android 手机实机验证，其中下载页的长按和电脑上的右键未验证，iPhone / iPad 和 Android 平板待验证）：
  - 发现页内容区左右滑切换上一个 / 下一个分类，分类栏跟着滚动，下划线滑到新分类；下载页左右滑切换「下载中」「已下载」「合并」，多选时不响应。切换时旧内容向滑动方向退出、新内容从另一侧进入，点分类和标签也一样；新分类还没加载出来时旧内容先变暗停留，加载好再换，不再闪一下空白页。看过的分类会保留列表，切回来不用重新加载，下拉刷新照常重新获取。
  - 详情页选集区左右滑切换分组（如 1-30 到 31-60），分组按钮自动滚到可见位置；手机详情页可下拉刷新，与右上角刷新相同。
  - 再点一次底部导航的当前标签回到列表顶部，发现页已在顶部时再点会刷新；平板和电脑的侧边栏同样生效，在子页面时直接回到该标签首页。
  - 长按追剧、观看记录、已下载的剧、下载任务和已下载剧集，直接进入多选并选中这一项，不用先点「编辑」。
  - 长按发现页和搜索结果里的海报快速追剧 / 取消追剧，底部提示可撤销；长按最近搜索可单独删除一条。电脑上右键效果相同。
  - 手机竖屏播放时双指张开，画面放大铺满屏幕，去掉长屏手机上 9:16 短剧的上下黑边（两侧略有裁切），双指捏合恢复完整画面，退出播放页后还原。捏合过程中不会误触切集、拖进度或长按。

## 1.0.6+106

- 新增使用条款：首次打开时先显示使用条款，说明开源、与各站源无关、不存储分发内容、下载内容请于 24 小时内删除、不得在公开平台分享、站源内容需自行鉴别且不承担财产损失、匿名统计范围和免责事项。条款页打开后先倒计时 30 秒。手机、平板和桌面在倒计时结束后才能在输入框里输入，需手动输入「我已确认并同意以上使用条款」才能点「同意并继续」；电视上倒计时结束后直接点「同意并继续」，可用遥控器上下键逐条查看条款。同意后不再弹出，条款改版时会重新要求同意。已在用的设备升级后也会弹出一次。
- 真果鉴更名，新名称以本页标题和安装包为准，Android、iPhone / iPad、macOS、Windows 的桌面名称、窗口标题和应用内名称同步更新，电视桌面横幅改为只显示图标。包名同时更换，Android、iPhone / iPad、macOS 上不会覆盖升级旧版，新旧两版可同时安装，旧版需手动卸载，原有设置、追剧和下载记录不会带过来。设置 › 关于中匿名使用统计的说明改为「所属版本」（开发快照，未在各平台实机验证）。
- Windows 数据目录改为按包名存放：红果鉴为 `%APPDATA%\com.guoapp.phoenix`，全站源版为 `%APPDATA%\<包名>`，两个版本不再共用同一目录。升级后首次启动时，旧目录 `%APPDATA%\真果鉴\真果鉴` 里的设置、追剧、收藏、缓存和默认下载目录会整个移到新目录；旧目录原本由两个版本共用，只会归先启动的那个版本，另一个版本从空白开始。新目录已有数据时不迁移；迁移失败（如旧版仍在运行、文件被占用）时保留旧目录，不删除任何文件。

## 1.0.5+105

- 真果鉴新增站源「黑桃」（heitaodj.com 黑桃短剧）：「全部」列出全站剧集，另可选站点分类，支持翻页、详情、分集和在线搜索。海报左下角照搬站点角标（如「6集」「完整版」），站点没有角标的剧看过详情后显示「共 N 集」。默认关闭，可在站源管理中打开。
- 修复真果鉴的「黄豆」站源打不开：站点换了域名，原来写死的主域名 tideember.cc 已经解析不到，唯一写死的备用域名 xqjurgek.top 证书也过期了、证书上的域名还对不上，所以每次换线都必然失败。改用站点当前的可用域名池（ferncider.cc、onyxripple.cc、reeflumen.cc、niniharbor.top、halomeadow.top、larksummit.icu），主线路连不上时按顺序换到下一个，全部换完才报错；换域名属于换目标，不再空等重试间隔，连不上时能更快恢复。站点显示名也从域名改为「黄豆」（#76）。
- 修复黄豆站点自制剧详情页显示「播放 0」：站点不给这类剧提供播放量，现在播放量为 0 时不再显示，其余站源同样处理。
- 新增弹幕样式设置：字号改为 60%～200% 连续可调（原来的小、标准、大、特大设置照常生效），另可调颜色、透明度、加粗、描边和阴影，还能选弹幕占画面顶部四分之一、一半或全部，改动立即生效。入口在播放页 ›「播放设置」›「弹幕样式」，以及设置里新增的「弹幕」分组（#74）。
- 新增弹幕屏蔽词：最多 60 个，单个最长 40 字，匹配时忽略大小写、全角和标点。含屏蔽词的弹幕直接不显示，这一段全被屏蔽时播放页提示「这段弹幕都被屏蔽了」（#74）。
- 修复平板横屏、桌面播放时自动连播下一集，底部进度条和右下角暂停图标会一闪而过（#77）：播控已经隐藏时，换集不再把它们显示出来。
- 修复 Windows 上系统开启「使用设置脚本」（PAC 自动代理）时 App 无法联网：原来一律报「系统使用自动代理脚本」，现在网络设置为自动时会执行 PAC 脚本，按地址选择代理或直连；脚本取不到时退回系统静态代理或直连。网络设置里的系统代理状态显示「已读取系统自动代理脚本」。

## 1.0.4+104

- 真果鉴新增站源「禁果短剧」（jinguoduanju.app 网页版，与同名的「禁果」App 不是同一个产品，剧库不同）：目录、详情、分集和播放走网页同一套接口。可选推荐、热度、站点分类和题材，支持在线搜索和翻页；站点不分页，翻页时复用第一页取回的整份目录，不再每页重新下载。播放权限以站点接口返回为准，目前站点对会员和金币解锁剧集也直接放行；站点拒绝播放时提示需要会员或解锁，不会代为解锁。站点不少剧本身只有 1 集。默认关闭，可在站源管理中打开。
- 真果鉴新增站源「禁果」（禁果短剧 App，com.hgaidj.ozThree）：与黄果旧版是同一套后台的另一个部署，但剧库不同。可选精选、最新和站点分类，支持在线搜索和翻页；访客会话自动注册并保存，失效后自动重新登录；主线路不可用时自动切换到同一部署的备用线路。付费集（需金币或会员）在分集列表标为 VIP，播放时提示需要解锁，不会代为解锁，也不会播放站点给未解锁分集的广告片花。默认关闭，可在站源管理中打开。
- 修复青空播放报「暂无可用播放地址」：青空现在要求登录后才能播放。设置 › 站源新增「站源账号」，点进去登录青空账号：输入用户名或邮箱和密码，再拖动滑块完成安全验证即可登录；没有账号可点链接到浏览器注册。登录状态保存在本机，过期前自动续期；未登录或登录失效时，播放页不再报笼统的错误，原来的「重试」换成「去登录」，点击直接弹出登录框，登录成功后自动重新播放。仅管理员可登录和退出。电视上可用遥控器完成验证：按左右方向键移动拼图块，对齐后按确定键。输完用户名按「完成」或回车直接跳到密码框。电视上进入站源账号页时焦点直接落在青空账号上，退出登录后焦点也不会丢失。
- 修复车机、电视、投影等 4K~6K 大屏上字号和按钮过小、几乎无法阅读和点击（#73）：Android 上屏幕逻辑短边超过 1000dp 时，界面整体等比放大到接近平板的尺寸，布局仍按平板或电视排列；手机和平板不受影响。放大后运行中切换深色模式、字体大小和语言照常生效（已在模拟大屏上验证，未在真实车机和电视上验证）。
- 修复野果站点改版后无法加载（「野果页面未提供有效的接口入口」）：站点改为通过当前线路下的接口地址取数据，现在从站点脚本中识别这种写法。野果线路换为 `attract.vgbyziuz.cc`、`as.vgbyziuz.cc`、`anyway.vgbyziuz.cc`，原线路 `analyze.buxefaex.cc` 保留为最后的备用，主线路连不上时依次切换。
- 设置 › 播放新增弹幕字号和弹幕颜色（#65、#68）：字号可选小、标准、大、特大，颜色可选白、黄、青、粉、绿，手机、平板、电视和桌面的播放页都按设置显示；字号调小后同样高度的画面能排下更多行弹幕（最多 4 行）。目前只有红果提供弹幕。
- 显示评分（#51）：站源提供评分时，详情页在集数下面、题材上面显示「评分 8.6」，首页除「推荐」外的分类和榜单在海报右下角标出评分，十分制保留一位小数；目前读取红果、黄果 AI、剧果和青空的评分，红果推荐页的剧接口不带评分，打开详情后会在后台按剧名搜一次红果补上；没有评分的剧不显示这一行。剧果和青空原来把评分放在标签里，现在不再重复显示。
- 手机竖屏播放新增自动隐藏播控（#54、#56）：开始播放、继续播放、切集或拖完进度后 3 秒，标题栏、进度条和选集栏淡出，系统状态栏和导航栏一起收起，只留画面；单击暂停时重新显示。隐藏时单击、上下滑切集、左右滑拖进度和长按倍速照常可用。可在设置 › 播放关闭「竖屏自动隐藏播控」，或只关闭「状态栏跟随播控隐藏」保留系统栏，两项默认开启。
- 合并视频改为后台任务（#53）：在已下载剧集里选好集数点「合并」后直接加入队列，不再弹出关不掉的进度框，可以离开页面继续使用；「下载」新增「合并」页，逐个显示等待、合并进度百分比和预计剩余时间，可取消单个任务、清除已结束的任务，完成或失败时弹出提示。「已下载」新增「批量合并」，可多选几部剧，每部剧的已下载集各自合成一个文件。Android 合并期间保持后台服务运行，合成后直接存到 Movies/剧名 文件夹，不再每次选保存位置；合并和迁移下载目录不能同时进行。Windows / macOS 批量合并时只选一次保存文件夹。

## 1.0.3+103

- 红果去掉已失效的第三方备用取流接口，App 和网页都取流失败时不再多等一次请求，报错里也不再出现备用接口的连接错误。
- 修复首次安装后打开红果视频容易报「红果设备注册暂不可用」：设备注册遇到网络波动或超时不再锁住 10 分钟，下次请求直接重试；只有红果明确拒绝注册时才暂停，提示里会带上被拒绝的原因。
- 首次启动时先注册红果设备：关掉检查更新提示后弹出「正在注册设备...」，红果设备和辅助设备都注册成功后自动关闭，之后才加载推荐等内容；注册失败时显示原因，可点「重试」或「网络设置」改代理，不能跳过。已注册过的设备直接进入；老版本升级后会弹一次，只补注册辅助设备。
- 包名改为红果鉴 `com.guoapp.phoenix`、真果鉴 `com.guoapp.all`，Android、iPhone / iPad、macOS 统一，红果鉴和真果鉴可同时安装；iPhone / iPad 上真果鉴的桌面名称不再显示为「红果鉴」。旧版不会被覆盖升级，需手动卸载，原有设置、追剧和下载记录不会带过来。
- 黄果 AI 改用站点自己的接口：分类列表、详情和分集、播放地址、热播 / 推荐 / 潜力榜都直接读接口数据，不再解析网页，站点改版后不容易出现剧名乱码、分集缺失或取不到播放地址；搜索改为在线搜索黄果全站并支持翻页，不再只搜本机缓存。已有的追剧和下载记录继续可用。
- 黄果 AI 新增发布页当前的 `lbvrhyir.cc` 和上一批 `xxbgwypx.cc` 线路，主站连不上时会自动换线；随机备用线路改为在这几个域名之间轮换，不再只用 `ediayikma.cc` 一个域名（开发快照，未在 App 内验证）。
- 修复 Windows 上开着输入法、划词翻译、读屏等会读取界面的软件时，播放页最大化或全屏后点进度条、音量条闪退（#67）：Windows 版不再向这类软件提供应用内的控件信息，读屏软件只能读到窗口本身。各平台播放器的进度条和音量条也改为不会打乱系统的辅助功能信息。

## 1.0.2+102

- 检查更新和使用统计新增国内可直连的线路，原线路连不上时自动切换。
- Windows 和 macOS 启动时恢复上次的窗口位置和大小（最大化、全屏和小窗时不记录，启动时总是普通窗口）；上次所在的显示器不在了就用默认位置。Windows 首次启动的默认位置改为主屏幕居中（macOS 上为开发快照，未在 Mac 上验证）。
- 本地的用户、设置和记录改为按用户、按类别分文件保存，升级后自动迁移：播放时只重写观看记录；某一类记录的文件损坏时只清空这一类，不再锁住整个应用。备份新增检查更新、使用统计、自动导出和删除副本、电视字母键盘几项设置。
- 修复手机和平板看剧时下拉通知栏、收到消息弹窗或打开其他应用的小窗 / 分屏后视频自动暂停；现在只有真正切到后台、锁屏时才暂停（开发快照，未在设备上验证）。
- 修复电视上新建 / 编辑用户的用户名、密码框和切换用户、从备份恢复时的管理员密码框按确认键不弹输入法，改为和搜索框一样由系统输入法输入。代理地址弹窗同样改用系统输入法，并去掉显示 / 隐藏按钮，地址直接显示（代理地址为开发快照，未在电视上验证）。
- 播放器记住上次的音量：电脑和手机全屏播放时调过的音量换剧后不再跳回 100%，静音不记录；电视和手机滑动调的是系统媒体音量，不受影响（#61）。
- 升级到 Flutter 3.47.9：HTTPS 连接不再信任已被攻破的 eMudhra 中间证书，Android 14 及以上改用系统可更新的根证书库；修复 Flutter 已知的 Windows 正式版卡死问题。合并视频用的 FFmpeg 组件同步更新。

## 1.0.1+101

- 修复红果搜索失效：改用红果 App 的剧集搜索，滑到底部继续加载下一页，不再频繁报错。
- 手机和平板播放手势：竖屏短剧左右滑动快进快退；横屏全屏再加左半屏上下滑调亮度、右半屏上下滑调系统媒体音量，亮度只作用于播放页，退出后恢复；横屏双击两侧快退 / 快进和上下滑调亮度 / 音量可在设置 › 播放中分别关闭（iPhone / iPad 上为开发快照，未在设备上验证）。
- 新增小窗播放：Android 手机和平板点播放页的「小窗」（竖屏短剧在长按画面弹出的「播放设置」里）进入系统画中画，小窗内可播放 / 暂停、切上下集；设置 › 播放可开启「离开应用时自动小窗」（默认关闭）。Windows 和 macOS 点播控栏的「画中画」把窗口缩成置顶小窗，可拖动、拖边缘等比缩放，悬停显示播控，双击或点「还原」回到原窗口，点「关闭」退出播放，会记住上次的位置和大小。iPhone / iPad 和电视不提供（macOS 上为开发快照，未在 Mac 上验证）。
- 电脑播放页按 F11 进入或退出全屏，焦点在控件上时也能用。
- 修复 Windows 上窗口最大化时进入全屏，标题栏不隐藏、两侧露出桌面；退出全屏后恢复原来的窗口状态。
- 修复部分电视放完一集后卡住、不能自动播放下一集：设置 › 播放新增「预开下一集」，电视默认关闭，手机、平板和电脑默认开启。
- 启动时检查新版本，有新版时每次启动都会提示，可选择更新、忽略、忽略此版本或不再提醒；另有匿名使用统计，只发送随机编号、版本号、平台和红果鉴 / 真果鉴。两项可在设置 › 关于中分别关闭；关于页另有「检查更新」，关掉启动检查或忽略过的版本也能手动查到（iPhone / iPad 上为开发快照，未在设备上验证）。
- 新增 macOS 版：macOS 12 及以上，Apple 芯片和 Intel 通用 dmg，未经公证，首次打开前需在终端执行 `xattr -dr com.apple.quarantine`；跟随系统强调色和系统代理，播放页可进入全屏（开发快照：只出 Apple 芯片的版本曾在 Mac 上实机验证，改为通用包后未在 Mac 上验证，Intel、系统代理和导出备份均未验证）。
- 恢复多集合并：已下载剧页点「编辑」选 2 集以上（可以像下载选集那样划选）再点「合并」，按集号顺序无损拼成一个 mp4，另存到自选位置（iPhone / iPad 存到「文件」App 里本应用的「合并视频」文件夹）；所选集的分辨率或编码不一致时不合并，并提示是哪几集；成品不在 App 里列出（Windows、Android 已验证；iPhone / iPad 和 macOS 上为开发快照，未在设备上验证）。
- 电视顶栏在追剧、我的页也显示站源名、切换站源和搜索，焦点从 Tab 往右能直接走到这两个按钮。
- 首页按返回键不再直接退出，提示「再按一次返回退出应用」，2 秒内再按一次才退出。
- 修复小米电视等按确认键不弹输入法：电视上的搜索框（搜索、追剧、观看记录）改为由原生输入框唤起系统输入法，打的字实时显示在搜索框里；设置 › 外观新增「搜索用字母键盘」，开启后按确认键弹出字母键盘，可按拼音首字母输入，右侧实时列出匹配的剧。追剧和观看记录的搜索也支持拼音首字母（小米电视上为开发快照，未在设备上验证）。
- 设置 › 目录与空间新增「恢复默认下载目录」，把已下载内容迁回应用默认目录；修复进入该页时报「无法读取下载目录」。
- Android 默认下载目录改为 `Android/data/<包名>/files/downloads`，已在应用私有目录下载过的继续留在原处，可在目录与空间点「恢复默认下载目录」迁过去。新增导出到 `Movies/剧名/第01集.mp4`，相册和文件管理器可见、卸载后保留：已下载剧页「编辑」选集后点「导出」；设置 › 目录与空间可开启「下载完成后自动导出」，并分别设置自动导出、手动导出后是否删除 App 内副本（开发快照，未在设备上验证）。
- 修复电脑断电或强制关机后打不开、报 `FormatException`：设置文件改为先写临时文件再替换，并保留上一版；文件损坏时自动改用上一版启动（开发快照，未在电脑上实际断电验证）。

## 1.0.0+100

界面整体重建，手机、平板、电脑和电视分别适配。

### 界面与导航
- 新主题：跟随系统取色（Android 12 及以上跟随壁纸，Windows 跟随强调色）或 6 个预设色板，浅色 / 深色 / 跟随系统照旧；主题色随备份导出。
- 导航改为发现 / 追剧 / 我的：手机用底栏，平板和电脑用侧栏（可展开或收起，会记住选择），电视用顶部 Tab；宽屏的子页面在侧栏右侧打开。
- 界面模式分自动识别、电视、手机、平板、窗口（只有电脑提供）；手动选定后不再随窗口宽度切换。电视模式强制横屏，手机模式锁定竖屏（iPhone 上为开发快照，未在设备上验证）。
- 焦点导航只在电视端启用：按钮获焦放大加描边，长条只显示描边，外框在元素之间平滑移动；电视页面边距统一，避免被过扫描切掉，不再显示屏幕返回按钮。手机、平板和电脑不再显示焦点外框。
- 新应用图标：Android 改为自适应图标，支持主题图标；电视桌面横幅改为浅色底。

### 发现与搜索
- 站源切换放在站源名旁边；分类用文字 Tab：推荐 / 全部 / 各榜单 / 各题材。榜单并入分类，封面标出名次，不再显示热度。
- 第一个 Tab 顶部有大卡片，显示本站源最近看过的剧或推荐的第一部。
- 滑到底部自动加载下一页；下拉或点「刷新」重新拉取当前分类，不再触发整库更新。
- 修复剧库缓存越积越大，最后提示「剧库超过本地保存上限」、无法继续加载：每个分类的缓存最多保留前 5000 部，旧版整库更新留下的大缓存会自动缩减。
- 红果推荐改用「找剧」混排流，每次加载约 12 部；红果题材改用红果 App 的题材筛选。
- 新搜索页：只搜当前站源，保留最近搜索，红果有输入联想；黄豆和黄果的三个入口只能搜本机缓存。

### 详情
- 封面模糊作底，显示集数、完结状态、分类、播放量、标签和简介；选集每组 30 集，打开时落在续播那一集，看过的集变浅，VIP 集有标记。
- 平板和电脑分左右两栏；电视一屏放下，左栏是信息和按钮，右栏是 6 列选集。
- 打开详情页时在后台预先缓冲续播那一集，点「继续播放」立即开始。
- 红果多季切换和站源诊断入口暂未恢复。

### 播放
- 电脑：左边视频、右边选集栏，可宽屏、全屏；鼠标悬停弹出清晰度、倍速、音量；支持空格、Enter、方向键、M 等快捷键。
- 手机竖屏视频：沉浸式，上下翻页切集；长按画面打开「播放设置」，长按左侧 2 倍速，可锁定。
- 手机横屏视频：竖着拿时视频在上、简介 / 选集在下，转成横屏自动全屏；双击两侧快退 / 快进，长按 2 倍速。
- 平板：横着拿同电脑，竖着拿同手机，全屏期间锁定横屏。
- 电视：播控浮在画面上，隐藏时按左右键快退 / 快进 10 秒；返回键依次关闭选项、收起播控、退出。换集回详情页选。
- 选集栏可多选下载（点选或拖选）；下一集提前缓冲，翻页和自动连播直接接上；倍速、清晰度和弹幕开关会记住。
- 画中画和画质增强暂不提供。

### 追剧与观看记录
- 追剧只分追和不追，旧版的想看 / 在看 / 已看不再使用。追剧按钮在详情页和播放页（电视播放页没有）。
- 追剧页：有新集的剧排在「有更新」，标出「N 集更新」；可搜索、按站源筛选、多选取消追剧。后台每 30 分钟检查一批未完结的追剧。
- 观看记录页：按今天 / 昨天 / 更早分段；可搜索、按站源筛选，可多选删除，「清空」只清当前列出的记录。
- 「我的」页：用户卡、最近观看、下载概况和设置入口；底栏 / 侧栏的「我的」图标显示正在下载的集数。

### 下载
- 下载页分「下载中」「已下载」：单集可暂停、继续、重试，也可全部暂停 / 全部继续，或多选取消；「已下载」按剧显示，点进去可播放、删除、补齐缺集。
- 详情页「下载选集」打开选集页，可点选、拖选或全选。
- 每集下载完自动转成普通 mp4（红果先解密，m3u8 合成一个文件），保存为「下载目录 / 剧名 / 第 N 集.mp4」，可以直接拷出使用；转换失败可单独重试。Android 切到后台时，会等转换完成再退出。旧版下载的分集保持原样。
- 关闭站源时暂停它的下载，重新开启后要手动继续。
- 修复 Windows 上下载目录不能迁到其他盘，提示「新目录不能与原下载目录互相包含」。
- 电视端不再提供下载入口。

### 设置与用户
- 设置分外观、播放、下载、站源、代理、用户、关于、诊断 8 组；宽屏和电视左右分栏，改动立即保存；没有权限的项置灰并注明原因，不再隐藏。
- 「播放」组：默认倍速和默认清晰度（与播放器同步），解码方式可选默认 / 硬解 / 软解；Android 上有兼容渲染模式。
- 站源管理改为一层列表，11 个站源各有一个开关，只有管理员能改；红果鉴不显示这个入口。
- 用户管理：轻点即切换用户，管理员可添加、编辑、删除用户，并设置能访问的站源和是否允许下载。新增启动解锁页，本地配置损坏时可从备份恢复。
- 「关于」组新增 GitHub 和 Telegram 链接。

### 站源
- 修复红果推荐、分类、详情和播放提示「接口未返回有效数据」：补全播放签名，取流改用注册的设备号，被拒时自动换号。
- 黄果 AI 和黄果视频显示「已完结 / 连载中」。
- 精简播放诊断日志：只记录出错的情况，日记页显示为可读文字。

### 移除
- 设备互联（局域网同步、推送播放）和 Emby 导出；旧备份仍可导入。Android 不再申请组播权限，iOS 不再申请本地网络权限。
- 多集合并：每集已经是独立的 mp4；旧版合并出的文件留在下载目录，App 不再列出。
- 发现页的整部剧多选下载；剧果、野果、帝果与目录重复的榜单；站源管理里的更新剧库、连接检测等功能。暂时移除排序与筛选、黄豆 VIP 隐藏和剧集长按菜单。

## 0.2.78+88

- 修复红果播放、下载、剧集详情和推荐翻页全部提示「红果 App 接口未返回有效数据」，0.2.77 的换号也无效。原因是红果开始校验请求签名，播放签名现已补全设备号、授权号和机型信息。0.2.77 加入的设备号注册和被拒换号不再使用。

## 0.2.77+87

- 修复部分设备上红果播放、下载、剧集详情和推荐翻页一直提示「红果 App 接口未返回有效数据」：红果改用向官方注册的设备号，被拒绝时自动换一个新设备号重试（最多 3 次），能用的设备号会保留下来；注册失败时沿用原设备号，10 分钟内不再重复注册。接口偶发的空响应也会自动重试，不再直接报错。

## 0.2.76+86

- 修复剧集封面上的追剧标记挡住「共 N 集」、看不出是否更新：标记移到集数上方，两者同时可见。
- 修复电视端榜单页遥控器移到列表后焦点卡在第一项、无法继续上下移动或返回。
- 电视端播放页播控条显示时按返回键先收起播控条，播控条隐藏后再按返回才退出播放页。
- 修复电视端观看记录、追剧和下载页的搜索框获得焦点后无法移出、不弹输入法：遥控器上下键可移出搜索框，按确认键重新唤起输入法，按返回键收起输入法并移出搜索框。

## 0.2.75+85

- Android 最低系统版本从 8.0 降到 7.0，Android 7.x 设备可以安装。7.x 系统不支持画中画，该入口不会出现。（未实测）
- 电视端播放设置新增「兼容渲染模式」：开启后改用 Skia 渲染（关闭 Impeller），用于排查切换解码方式后仍有声音没画面的电视盒子；切换需确认后自动重启应用生效，播放日记首行记录当前渲染方式。
- 修复系统关闭动画（过渡动画缩放为 0）的设备上弹幕飞得极快、看不清：弹幕滚动不再受系统动画缩放影响，始终按 8 秒穿过画面。

## 0.2.74+84

- 电视端播放设置新增「解码方式」：硬解（默认）保持原有设置；硬解（兼容）和软解（兼容）关闭电视端的 PBO 上传与跳过去块滤波 / IDCT 等加速项，用于排查部分电视盒子有声音没画面的问题，切换后从当前位置重新加载。
- 播放日记新增视频输出诊断，记录实际使用的解码方式、视频输出和像素格式。

## 0.2.73+83

- 剧库启动更快：同一份站源缓存只读取一次，启动时不再因上一次已完成的更新而重复加载整个剧库，剧集数据的 JSON 解析移到后台 isolate，本地追剧数据也不再重复刷新。
- 海报加载更快：HEIC 海报改为最多 3 张同时转码，并优先处理当前屏幕上的海报；缓存清理改为后台节流执行，转码缓存上限调整为 1000 张 / 96MB；已加载过的海报再次出现时直接使用本地文件。
- 首页剧库改为每次展示 60 部，滚到底部再展开下一批；快速滑动或拖动滚动条时，只为停留在屏幕上的海报发起加载，划过的海报会撤销尚未开始的请求。
- 红果剧库首次加载（或清空缓存后）不再一次翻完几十页才显示，首屏只取约 160 部，其余随滚动继续加载；后台更新剧库仍按原来的页数补全。
- 红果剧库和推荐页每次请求从 18 部提高到 54 部，加载同样多的剧，请求数减为原来的三分之一。
- 追剧提醒不再依赖剧库是否完整：启动 30 秒后开始，每 30 分钟在后台检查一批在看或已看的追剧（每轮最多 10 部，同一部剧 6 小时内不重复检查，失败后间隔逐次加倍），发现新集会更新「N 集更新」提醒；想看、手动标记为已看和已完结的剧不检查，已关闭的站源不检查。（开发快照，未经真机验证）
- 播放页选集标题显示剧集状态（已完结 / 连载中），状态未知时不显示。
- 修复野果站源改版后无法加载（「野果页面未提供有效的接口入口」）：页面不再提供接口地址时，改从站点脚本中读取。
- 野果更新中转站地址并识别新的备用线路，主线路不可用时可自动切换。
- 修复版本号显示过时：诊断日志不再写死旧版本号，Windows 和 iOS 的「关于」页面也改为读取安装包里的实际版本。

## 0.2.72+82

- 修复红果源无法播放：红果 App 接口改用 Argus551 + Ladon 签名，并兼容新版播放信息的返回格式。
- Windows 切换到其他窗口时不再暂停播放、弹幕和画质增强，只有最小化或隐藏窗口时才暂停。

## 0.2.72+81

- 修复黄果 AI 剧集不对版：分集列表误把详情页的热门、推荐链接当作分集，导致不同剧的开头几集都是同一个视频、集数也与首页显示不一致。

## 0.2.72+80

- 修复发现页滑动加载更多时偶发的明显卡顿：剧集过滤不再对每一项重复计算站源分组，HEIC 海报缓存清理移到后台 isolate 执行。
- 修复 Windows 端部分剧集播放时画面右侧和底部出现绿边：硬件解码改为 d3d11va-copy 模式。
- 播放控制栏出现时不再整体压暗画面，只在顶栏和底栏处保留边缘渐变。
- 播放 / 暂停、上一集、下一集按钮从画面中间移到底部工具栏左侧（手机与桌面，TV 不变）。
- 修复 Windows 端画质增强始终保持原画：渲染环境判定不再依赖拿不到的 mpv 信息，增强着色器资源不再因换行符转换校验失败，着色器档在无法读取渲染 pass 时改用挂载状态确认生效。
- 修复关闭或切换画质增强时色度缩放设置无法还原导致增强被停用的问题。
- 移除 Windows 端「硬件增强」（d3d11vpp）档：硬解改为 d3d11va-copy 后该档已无法使用。

## 0.2.72+79

- 移除站源密码锁，以及连点「最近观看」打开密码锁的隐藏入口。
- 全站源版可在站源管理中逐个开关站源：黄豆、剧果、野果、帝果、黄果视频 / 黄果 AI / 黄果旧版默认关闭，其余站源默认开启。开关全局生效，仅管理员可以切换；关闭后等同当前用户没有该站源权限。
- 升级后原密码锁设置不迁移，敏感站源回到默认关闭；站源开关不包含在备份中。
- 修复站源管理页黄果分组内显示错误信息时页面构建失败的问题。
- 站源全部关闭时，发现页隐藏切换站源按钮，排序与筛选、多选下载、搜索按钮置灰。
