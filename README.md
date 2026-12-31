# DynamicIsland（免费灵动岛插件）

为刘海屏 iPhone 写的灵动岛风格插件，目标设备：**iPhone 12 / iOS 15.4.1 / Dopamine 越狱（rootless）**。

## 功能（v0.1.0）

- 刘海处黑色药丸，常驻显示：播放状态图标 + 歌名/时间 + 电量
- 点药丸展开：歌名、歌手、电量、播放/暂停按钮，弹簧动画
- 插上充电器时自动展开提示，几秒后自动收起
- 没在放音乐时显示时钟
- 药丸以外的区域触摸穿透，不挡正常操作

还没做的（后续可加）：音量 HUD、来电、计时器、AirPods 连接动画、设置页开关。

## 前提

1. iPhone 12 保持 iOS 15.4.1，**不要升级系统**
2. 已用 TrollStore + Dopamine 完成越狱，能打开 Sileo
3. 越狱前已备份

## 编译（只有 Windows 时：用 GitHub Actions 免费云端 Mac）

注入 SpringBoard 的插件需要 arm64e 格式，只有 Xcode 的链接器能生成，
Windows/WSL 本地编译的包在 iPhone 12 上大概率加载不了。所以推荐云端编译：

1. 注册 GitHub 账号，新建一个仓库（Public 或 Private 都行，Actions 免费额度够用）
2. 把本目录里的所有文件（含 `.github` 文件夹）上传到仓库根目录
   （网页上 Add file → Upload files，把文件拖进去即可）
3. 打开仓库的 Actions 页，选 “Build DynamicIsland deb”，点 Run workflow
4. 等几分钟变绿，点进这次运行，在 Artifacts 里下载 `DynamicIsland-deb`
5. 解压得到 `.deb`，传到手机用 Sileo 安装

## 编译（有 Mac，或装了 Theos 的 Linux/WSL）

```bash
# 1. 安装 Theos（只做一次，官方文档 https://theos.dev/docs/installation）
# 2. 进入本目录
cd DynamicIsland
export THEOS=~/theos   # 改成你的 Theos 路径
make package FINALPACKAGE=1
```

成功后在 `packages/` 里生成 `.deb` 文件。

> 说明：这份源码是在没有 iOS SDK 的环境里写的，没有实机编译验证过。
> 如果编译报错，把报错信息发回来，我帮你改。

## 安装到手机

任选一种：

- 把 `.deb` 传到手机，用 Sileo / Zebra 打开安装
- 用 Filza 点 `.deb` 安装
- 电脑和手机同一网络时：`make install`（需先在 Makefile 同目录建 `device.mk` 写手机 IP，或用 `THEOS_DEVICE_IP` 环境变量）

安装后注销（respring）一次，药丸就会出现在刘海上。

## 卸载

Sileo 里卸载 DynamicIsland，或删除后 respring。插件不写任何文件、不改系统设置，卸载即完全移除。

## 出问题怎么办

- **SpringBoard 崩溃循环**：Dopamine 有安全模式，进安全模式后在 Sileo 卸载本插件
- **药丸位置不对**：改 `Tweak.m` 顶部的 `kTopInset`、`kCompactWidth` 等常量后重新编译
- **歌名不显示**：MediaRemote 私有接口在不同 iOS 版本行为不同，把现象告诉我再调

## 文件说明

| 文件 | 作用 |
|---|---|
| `Tweak.m` | 全部插件代码（纯 ObjC，无 Logos） |
| `Makefile` | Theos 构建配置（rootless） |
| `control` | deb 包信息 |
| `DynamicIsland.plist` | 注入目标：SpringBoard |
