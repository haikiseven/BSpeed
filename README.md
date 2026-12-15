<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="BSpeed/App/Assets.xcassets/AboutIcon.imageset/Dark.png">
    <img src="BSpeed/App/Assets.xcassets/AboutIcon.imageset/Light.png" width="72" height="72" alt="BSpeed">
  </picture>
</p>

<h1 align="center">BSpeed</h1>

<p align="center">
  iPhone 和 iPad 上的网络测速工具，支持 CNSpeed、Apple CDN、Cloudflare 和 iperf3。
</p>

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="BSpeedThemes.png">
    <img src="docs/speedtest.gif" width="460" alt="BSpeed 浅色与深色界面同步演示下载、上传及 P90 曲线">
  </picture>
  <br>
  <sub>模拟测速演示 / <a href="BSpeedThemes.png">静态预览</a></sub>
</p>

## 安装

需要 iOS / iPadOS 17 或更高版本，以及支持 Swift 6 的 Xcode。

用 Xcode 打开 `BSpeed.xcodeproj`，选择设备并按 `⌘R`。真机运行前需在 **Signing & Capabilities** 中选择自己的 Team。

[使用指南](README.me) / [构建与配置](docs/DEVELOPMENT.md) / [CNSpeed 明文请求说明](docs/DEVELOPMENT.md#cnspeed)

## 致谢

[taierspeedtest](https://github.com/MiaM1ku/taierspeedtest) / [iNetSpeed-CLI](https://github.com/nxtrace/iNetSpeed-CLI) / [QQWry](https://github.com/nmgliangwei/qqwry.ipdb) / [ip2region](https://github.com/lionsoul2014/ip2region)（[许可](BSpeed/Resources/ip2region-LICENSE.txt)）
