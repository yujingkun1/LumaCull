# 拾光 iPhone 和 iPad 版

本压缩包包含 Xcode 工程、离线界面和未签名的设备构建。未签名 IPA 不能直接点击安装。

- 免安装体验可在 Mac 或 Windows 的拾光中打开「手机选片」。手机与电脑接入同一可信 Wi-Fi，用相机扫描二维码。页面在手机本地处理选中的照片，电脑只供给界面资源。
- 要安装独立应用，在装有 Xcode 的 Mac 打开 ios/LumaCullMobile.xcodeproj。在 Signing & Capabilities 选择自己的开发团队，使用自己可签名的 Bundle Identifier，连接 iPhone 并点击 Run。重新生成工程时在 ios 目录使用 XcodeGen 和 build.sh。
- 支持 iOS 16 及以上。导出时在系统分享面板选择存储到文件、存储图像或其他目标。预设和选片标记保存在当前应用中。换设备或重装前先导出预设。
- RAW 只使用相机内嵌预览。待删只标记并可复核，不会清理系统相册。
