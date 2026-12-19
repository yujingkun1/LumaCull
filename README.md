# 拾光 · LumaCull

拾光用于从整张存储卡里找出值得保留的照片和视频。先在本地完成粗选、连拍比较和复核，随后把选片送进 Lightroom、Photoshop，或者直接导出一张带拍摄参数的分享图。

[下载桌面版](https://github.com/yujingkun1/LumaCull/releases/latest)　·　[八款参数边框实拍对照](docs/Frames.jpg)　·　[调色界面](docs/Color.png)

## 第一次使用

| 系统 | 启动方法 |
| --- | --- |
| macOS 15 及以上 | 解压 LumaCull-macOS.zip，将 LumaCull.app 拖进「应用程序」。支持 Apple 芯片和 Intel。 |
| Windows x64 | 将 LumaCull-Windows-x64.zip 完整解压到本地，打开 LumaCull 文件夹里的 LumaCull.exe。请保留旁边的 _internal 和 licenses 文件夹。 |

无需安装 Python、下载模型或登录账户。Mac 包采用本机临时签名，未做 Apple 公证。Windows 包未使用发行商证书签名，首次打开下载的副本时系统可能提示来源未知。请确认来自本仓库的发布页。

1. **打开拍摄文件夹。** 可以拖进窗口，也能点「打开文件夹」。如有多层 DCIM 目录，开启扫描子文件夹。想清卡时，建议先在固定磁盘复制并备份一份。
2. **看一遍。** 照片和视频按文件名自然排序，DSC_2 在 DSC_10 前面。空格打开大图，左右键切换。P 保留，X 标为待删，U 撤销当前标记。打开自动前进后，用一只手就能连续选片。
3. **只比较难选的。** C 固定一张对比，左右键换另一张，Z 查看细节。可给候选评星。勾选多张后，标记与评星可批量处理。
4. **复核再清理。** 在「待删除」逐张查看，想留下的按 U 移出列表。点移到废纸篓或回收站，核对实际文件路径、组数和容量，最后确认。按 X 或接受相似建议只会改变标记。
5. **交付。** 需要继续精修时用复制原片，把已保留的素材送到新目录。想直接分享时选好照片按 E，选风格和边框，导出 JPEG 副本。

## 配对、回收与恢复

- 同目录的一份 RAW 和一份同名 JPEG 或 HEIF 组合为一张，优先用相机直出图浏览。不同目录的同名文件分开，视频也单独列出。遇到多份同名候选会分开显示，请按最终确认框中的路径核对。
- 选片记录写进本机资料库。移入回收站前会核对原文件及配对成员。如果原片已移动、更换或缺失，请重新扫描。不会连带清理同名 XMP、其他旁车文件或项目文件。
- **Mac** 可以从侧栏「恢复记录」按批次还原。原目录有冲突、原磁盘断开或文件已离开废纸篓时，先查看提示。已清空废纸篓的文件无法通过应用找回。
- **Windows** 在本机固定磁盘上，配对文件作为一个以 LumaCull 开头的文件夹进入系统回收站。需要恢复时还原该文件夹，将里面两份原片移回上级目录。如在暂存中断电，也请检查原目录旁的同名文件夹。移动盘、网络盘等无法可靠回收时会跳过。
- 撤销快捷键针对标记和星级。移动原片后应使用恢复记录或系统回收站。重要照片请另行备份，首次试用可用副本走完流程。

## 智能筛选

选择「智能精选」或开始本机分析。初次使用需要解码照片和运行模型，期间可以继续选片。大目录建议接上电源，直接从 SSD 浏览。缩略图按需生成，后台分析结果会保存在本机，重复打开同一文件夹可继续处理。

| 目标 | 操作 |
| --- | --- |
| 选某一天最好的 20 张 | 打开「智能精选」，把开始和结束日期设为同一天，数量填 20。相似场景限一张可减少连拍占位。缺失拍摄日期时筛选使用文件日期。 |
| 从连拍里挑一张 | 在「相似照片」对比每组的推荐图和其他帧，再决定是否将建议项标为待删。会避开已保留、已评星和筛选之外的照片。 |
| 找旅行风景和人像 | 选择「风景」或「人像」，可配合星级、日期和搜索。旅行人像可以同时符合两类条件。 |
| 给某位朋友选片 | 在「人物」点头像，给分组起名，再查看包含此人的照片，包括多人合影。Mac 端可合并重复分组、移除误匹配。 |

质量建议综合画面美感、清晰度和曝光。Mac 使用 Vision 和 Core ML，Windows 使用 NIMA、MobileNet、YuNet 及 SFace 等离线模型。两端的分数、排序和人物分组可能不同。侧脸、逆光、遮挡和小脸可能漏分或错分，检查结果后再做决定。人物名称由你填写。

## 一键调色与参数边框

1. 选一张或多张照片按 **E**。先看「这张怎么调」和亮度直方图，点推荐风格或应用建议，再用原图、效果和并排对比检查变化。可以调整强度及曝光、对比、饱和度、冷暖、色调、高光、阴影、褪色和分离色调。
2. 只想加框时，保留「自然原色」。从「参数边框」选择相机签名、留白画廊、黑金夜幕、胶片印样、分栏杂志、雾面衬底、旅行明信片或极简细线。
3. Mac 点「显示字段、地点与署名」，Windows 点「参数与文字」。**品牌、机型、镜头、焦距、光圈、快门、ISO、拍摄日期** 可以分别勾选。点「仅文字」可一次隐藏所有拍摄参数。
4. **地点、摄影署名和题注** 自由填写，留空就隐藏。地点仅取你输入的内容。批量导出共用这三段文字，每张照片单独读取相机信息。缺少的参数会跳过。
5. 导出时写入新的 sRGB JPEG，边框和文字会成为图像的一部分。批量输出前可先导出一张查看字号和排版。这里适合快速分享，后续调 RAW 请保留原片。

![拾光调色界面](docs/Color.png)

内置 15 款原创近似风格与自然原色。每款都附带说明和灵感出处。可以从人像的日系柔光、街拍的浓彩正片、风景的海岸青蓝开始。灵感包括[富士胶片模拟](https://www.fujifilm-x.com/en-gb/learning-centre/get-to-grips-with-film-simulation-modes/)、[理光 GR 图像控制](https://www.ricoh-imaging.co.jp/english/support/qa/gr-3/index.html)、[尼康云创作者分享](https://www.nikon.co.uk/en_GB/learn-and-explore/magazine/gear/three-new-looks-from-our-nikon-imaging-cloud-creators)和 [Ritchie Roesch 的 Portra 400 v2](https://fujixweekly.com/2020/12/30/fujifilm-x100v-film-simulation-recipe-kodak-portra-400-v2/)。这些调色未使用厂商专有 LUT 或机内算法，效果与特定相机直出有差异。

## 进入 Lightroom

- 用原片复制功能导出当前选择、已保留素材或筛选结果。保留同名双文件和子目录结构，有冲突时跳过。选择单独的目标文件夹可避免下次扫描重复导入。
- 可选生成星级 XMP。只在新复制且已评星的 RAW 旁新建，不覆盖已有旁车文件。已有 LR 编辑需要单独备份和转移。
- 如果原片已在 Lightroom 中，多选后用 Shift + ⌘ / Ctrl + C 复制不含扩展名的文件名列表。在对应目录按文件名筛选，注意不同目录可能有重名。

## 常用键

| 操作 | 按键 |
| --- | --- |
| 上一项 / 下一项 | ← / → |
| 预览或播放暂停 / 返回 | 空格 / Esc |
| 保留 / 待删 / 清除标记 | P / X / U |
| 星级 / 清星 | 1 到 5 / 0 |
| 撤销标记 | ⌘ Z 或 Ctrl Z |
| 连选 / 加选 | Shift 单击 / ⌘ 或 Ctrl 单击 |
| 并排对比 / 原始尺寸 | C / Z |
| 幻灯播放 / 静音 / 全屏 | S / M / F |
| 调色与边框 | E |

## 格式与隐私

- 可扫描 Nikon NEF / NRW、Sony ARW、Canon CR2 / CR3、Fujifilm RAF、DNG、RW2、ORF、PEF 等格式。使用 D90、Z8、A7S、EOS 20D、EOS R6、X-T3 样片核验读取路径。不同机型和压缩方式的完整解码依赖系统或 LibRaw，部分文件会使用相机内嵌预览，分辨率和色彩可能有差别。RAW 和 JPEG 成对时调色以直出图为准。
- 视频预览取决于系统或 Qt 多媒体解码器。Mac 遇到无法直接播放的编码时，可用已安装在常用 Homebrew 目录的 FFmpeg 生成临时播放副本。专业视频 RAW 和部分编码可能只能列出文件。
- Mac 本地记录位于 `~/Library/Application Support/LumaCull`，Windows 位于 `%LOCALAPPDATA%\LumaCull`。设置中可清理缓存和分析数据。资料库包括选片标记和人物特征，请像管理照片一样保护它。两端的资料库独立。
- 默认的本机分析不发送照片。Mac 在素材信息里另有可选的外部评分。填写兼容视觉 Chat Completions 的完整 HTTPS 地址、模型名与密钥，本机服务也可用 localhost。只有确认发送后才会发送所选照片最长边 768 像素的 JPEG 预览。预览去掉原文件信息，画面内容仍可见。密钥只保留在本次运行中，服务商可能计费。Windows 使用离线分析。

## 从源码构建

Mac 使用带 macOS 15 或更高版本 SDK 的 Swift 工具链。在仓库根目录运行以下命令。

```sh
swift test
./scripts/package-mac.sh
```

Windows x64 使用 Python 3.11 和 7-Zip，在 PowerShell 中运行以下命令。完整构建与测试步骤见 [Windows 工作流](.github/workflows/windows.yml)。

```powershell
Set-Location windows
python -m pip install -r requirements.txt pyinstaller==6.16.0
python -m unittest discover -v
python app.py --smoke-test
python licenses.py
./build.ps1
```

[Mac 模型授权](Resources/AI/NOTICE.md)　·　[Windows 模型授权](windows/models/NOTICE.md)　·　[调色参数及来源](Resources/Looks.json)

示例图使用 [raw.pixls.us](https://raw.pixls.us/) 及 [moon](https://github.com/code4fukui/moon) 的 CC0 相机样片。样张中的文字用于演示排版。
