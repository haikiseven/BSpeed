# BSpeed 构建与配置

[项目首页](../README.md) / [使用指南](../README.me)

## 构建

项目已包含 Xcode 工程。修改 `project.yml` 后用 `xcodegen generate` 重新生成。要构建模拟器版本，在项目根目录执行：

```sh
xcodebuild -project BSpeed.xcodeproj -scheme BSpeed -sdk iphonesimulator \
  -configuration Debug -derivedDataPath /tmp/BSpeedDerived \
  CODE_SIGNING_ALLOWED=NO build
```

## 离线归属地

默认使用 ip2region。可选的 QQWry 标准版放在 `BSpeed/Resources/GeoIP/qqwry.ipdb`，重新构建后优先用于国内地址。该文件不随仓库提供，请确认数据授权后再使用或分发。

## CNSpeed

App 并发查询一个 HTTPS 和两个明文 HTTP 控制入口，每个限时 6 秒。首个返回有效出口信息的入口负责匹配节点，其余查询取消。匹配限时 10 秒，失败后不切换入口。

**明文传输**：即使 HTTPS 可用，App 也会发起两个 HTTP 查询。若 HTTP 入口先返回，匹配所需的出口 IP、地区和运营商将以明文发送。测速节点也使用 HTTP，接收随机安装标识，不读取设备 IMEI。

## 其他网络请求

- **Apple CDN**：优先用 AliDoH 解析，失败或候选均不可用时回退到系统 DNS。「查找更多节点」会额外查询 Cloudflare DNS。
- **Cloudflare**：使用系统 DNS 自动调度。两种 CDN 均在首次探测成功后固定本轮 IP。
- **公网 IP**：优先采用测速源返回的同族地址，缺失时通过 HTTPS 查询 ipify。局域网 iperf3 不查公网 IP。
