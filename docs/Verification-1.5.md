# 拾光 v1.5.0 批量复制验收记录

2026 年 12 月 22 日 · [代码 8e64a8a](https://github.com/yujingkun1/LumaCull/tree/v1.5.0) · [下载与校验](https://github.com/yujingkun1/LumaCull/releases/tag/v1.5.0)

## 验收结果

| 测试环境 | 结果 |
| --- | --- |
| macOS | 14 组共 48 项 Swift 测试通过。实际打开「已保留」和「复制已保留」窗口。Apple 芯片与 Intel 通用包通过解压、资源比对与本机签名校验 |
| [Windows x64](https://github.com/yujingkun1/LumaCull/actions/runs/50960660545) | 62 项测试通过，含新增的 5 项复制测试及系统回收站测试。源码和打包后的 EXE 启动自检通过 |
| 独立交叉检查 | 在 Mac 上分别运行 Swift 版和 Windows 版的 Qt 源码，共用相同规则生成的临时目录。复核两端实际输出文件和手机同步冲突 |

## 批量复制

- 测试图库的 8 项素材中，5 项标为保留，含两组 JPG 与 NEF、单独的 ARW、单独的 JPG 和一段 MP4。默认范围产生 7 个原文件，包含筛选隐藏的保留项。待删、未标记及原目录里的 XMP 均未复制。
- 切到五星筛选并只复制筛选内的保留项，得到一组 JPG 与 NEF。仅筛选视频时得到一段 MP4。全量复制并开启星级选项后，额外生成 3 个 XMP。
- 大批量测试使用 10 个子目录，各目录重复使用同一套文件名，共 5,000 张小型合成 JPG、2,500 个 NEF 占位文件。两端均从 2,000 个保留项复制出 3,000 个原文件。每个相对路径和 SHA-256 均与预期一致。此项检查文件数量和正确性，未衡量大体积 RAW 的传输速度。

## 防止误复制与覆盖

- 空名单、取消、源目录与目标目录相同、重复发起操作均未写入原片副本。
- 目标已有同名 RAW 或 JPG 时跳过整组，其余各组照常复制。审核时发现已有同名 XMP 的处理有差异，修复后复测通过。开启生成星级 XMP 时，两端均跳过与已有 XMP 冲突的整组，原 XMP 保持不变。
- 在确认前通过本机 HTTP 接口模拟手机将一项移出保留，再把另一项加入。虽然总数没变，两端都要求重新核对。再次确认后只复制更新后的保留项。
- 扫描后替换测试用 RAW，配对的 JPG 也被跳过。复制操作没有更改输入文件的内容、修改时间、文件标识或选片标记。

本轮使用隔离的测试目录，未读取个人图库做复制测试。手机同步验证覆盖桌面端接口，未使用实体手机重新跑完整选片流程。Mac 采用本机临时签名，未做 Apple 公证。Windows 包未使用商业发行商证书。

## 复测入口

- Mac 在项目根目录执行 `swift test -j 5`，新增用例位于 [IOTests.swift](https://github.com/yujingkun1/LumaCull/blob/v1.5.0/Tests/LumaCullTests/IOTests.swift)。
- Windows 安装 `windows/requirements.txt` 后进入 `windows` 目录，执行 `python -m unittest test_copy_picks -v`。完整流程见 [Windows 工作流](https://github.com/yujingkun1/LumaCull/actions/runs/50960660545)。
