# 拾光 v1.4.1 手机共享验收记录

2026 年 12 月 20 日 · [代码版本 6c64c82](https://github.com/yujingkun1/LumaCull/tree/v1.4.1) · [下载与校验](https://github.com/yujingkun1/LumaCull/releases/tag/v1.4.1)

## 实际验证范围

| 环境 | 结果 |
| --- | --- |
| macOS | 45 项 Swift 测试通过。Apple 芯片与 Intel 通用包签名校验通过，本机安装、启动与资源比对通过 |
| [Windows x64 原生构建](https://github.com/yujingkun1/LumaCull/actions/runs/50639275176) | 57 项测试通过，含回收站测试、实时共享、拒绝过期写入，以及收起二维码与停止共享。源码和打包后的 EXE 启动自检通过 |
| 手机浏览器与桌面服务 | 在 Mac 上运行 WebKit 与 Chromium，分别连接 Swift 和 Windows Qt 源码运行的两个服务，四种组合全部通过 |
| 多人同步与大图库 | 通过两个浏览器同时浏览同一目录和同步末张照片的标记、星级。每端 5,000 张合成 JPEG，另有 2,500 个配对 NEF 占位文件 |
| 旧功能 | 原有手机本地模式的选片、预设、离线重开和 ZIP 导出回归通过，桌面预设交换及 JPEG 对照通过 |

## 独立审核与复测

- 从二维码读取桌面服务地址，两种桌面端各生成 20 个有效临时地址。测试只绑定回环地址。未开启个人图库共享。
- 检查自然排序、同名 RAW 合并、JPEG 旋转与去除原文件信息、视频封面、H.264 实际播放与拖动。检查大于 4 GB 的字节范围计算，另以短视频验证实际分段内容。
- 手机标记并评星后在桌面复核与撤销，桌面手动编辑后在手机查看。两客户端同时提交互斥标记时有一方收到冲突提示，修改不同字段则均保留。测试重复请求、断线丢包和后台恢复，未确认写入不会自动重放。
- 电脑打开删除确认框时，手机不能修改标记或星级。替换配对 NEF 后，原组合无法继续读取预览或更新标记。停止共享时，两种浏览器均移除播放中的视频与缩略图并遮挡图库，旧链接无法继续连接。
- 两种桌面服务在大图库测试中均按需加载。从首屏跳到末屏，WebKit 只请求了 29 张缩略图，Chromium 请求了 35 张。所有 7,500 个文件的摘要、修改时间和文件编号保持不变。结果只反映此次测试尺寸和滚动路径。
- 检查双击放大、拖动、上滑保留、下滑待删和左右切换。v1.4.1 增加 568 × 320 小横屏的布局断言。测试中预览区高度从 87 增至 257 个 CSS 像素。

## 复测入口

在 Mac 上准备 Swift、Windows 版 Python 测试依赖、Node Playwright、WebKit、Chromium 和支持 libx264 的 FFmpeg。测试脚本在临时目录创建样片，运行后清除。

```sh
swift test
python -B qa/live_e2e.py mac
python -B qa/live_e2e.py windows
python -B qa/live_e2e.py mac --large
python -B qa/live_e2e.py windows --large
```

[Swift 测试](https://github.com/yujingkun1/LumaCull/blob/v1.4.1/Tests/LumaCullTests/LiveGalleryTests.swift) · [Windows 测试](https://github.com/yujingkun1/LumaCull/blob/v1.4.1/windows/test_live.py) · [浏览器脚本](https://github.com/yujingkun1/LumaCull/blob/v1.4.1/qa/live_browser.cjs)

## 尚未验证

本轮未使用实体 iPhone 或 Android 跨 Wi-Fi 连接。实际连接仍受防火墙、网络隔离、浏览器视频解码及手机可用内存影响。大图库负载使用合成文件，不代表一次解码数千份相机 RAW 的速度。共享采用临时局域网 HTTP，使用时请勿把链接转发给其他人。
