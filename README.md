<p align="center">
  <img src="android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="80" alt="Stouch Collector">
</p>

<h1 align="center">Stouch Collector Android</h1>

<p align="center">蓝牙采集控制端 · v1.11.7 · 中文 / English</p>

<p align="center">
  <a href="https://github.com/Stouching-Robotics/Stouch-E-collector-android-app/releases/download/v1.11.7/Collector_Android_Controller_v1.11.7-zh.apk"><strong>下载 Android 安装包（52.6 MiB）</strong></a> ·
  <a href="https://github.com/Stouching-Robotics/Stouch-E-collector-android-app/releases/download/v1.11.7/Collector_Android_Controller_v1.11.7-zh.apk.sha256">SHA-256 校验文件</a> ·
  <a href="https://github.com/Stouching-Robotics/Stouch-E-collector-android-app/releases/tag/v1.11.7">版本说明</a>
</p>

通过低功耗蓝牙（BLE）连接采集盒，在手机上选择传感器、查看相机预览、采集触觉基线，并控制录制的开始与停止。录制数据保存在采集盒中，手机可查看录制目录和设备状态。

## 首次连接

| 项目 | 要求 |
| --- | --- |
| 手机 | 建议使用 Android 8.0 或更高版本，支持 BLE，蓝牙已开启 |
| 采集盒 | RV1126B 搭配 Collector Service v0.3.12，或 STOUCH-H618 搭配 STOUCH-H618-V0.1.0 |
| 传感器 | 根据采集盒配置接入 Ego 双目相机、腕部 RGB、触觉指套、数据手套或 UMI 夹爪 |
| 应用 | v1.11.7（构建号 43），首次启动默认中文，可切换英文 |

1. **安装。** 下载上方 APK 并在手机上打开。按系统提示授予「附近设备」权限。Android 11 及以下还需授予定位权限并开启定位服务。
2. **连接。** 给采集盒上电，在应用的「设备」页点击「扫描设备」。核对设备名称或编号后连接，无需在系统蓝牙设置中手动配对。
3. **检查。** 进入「采集」页，勾选本次使用的设备，确认传感器已就绪、SD 卡已挂载且剩余空间充足。通过「设备预览」确认画面，按需采集触觉基线。
4. **试录。** 点击「开始录制」，确认采集盒返回录制状态。录制几秒后点击「停止录制」，等待停止确认，再到「数据」页核对新生成的录制目录。

> 如果界面显示「公开录制控制」，附近其他已连接的设备也能控制录制。请在可信环境中使用。

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| 扫描不到设备 | 检查采集盒供电、手机蓝牙及应用权限。Android 11 及以下请同时核对定位服务。 |
| 采集盒重启后未恢复连接 | 应用会尝试重新扫描。若仍未连接，请回到「设备」页重新扫描并核对目标设备编号。 |
| 「开始录制」不可用 | 确认已选设备、传感器状态和 SD 卡挂载情况。模拟模式下无法启动真实录制。 |
| 需要排查连接中断 | 在「日志」页导出诊断记录，记录问题出现的时间、采集盒型号及复现步骤。 |

## 目录导航

| 路径 | 用途 |
| --- | --- |
| [lib/](lib/) | Flutter 界面、[采集控制](lib/controller.dart)和[多板连接管理](lib/multi_board_manager.dart) |
| [lib/ble/](lib/ble/) · [蓝牙传输](lib/ble_transport.dart) | GATT 协议与蓝牙通信 |
| [预览](lib/preview/) · [录制](lib/recording/) · [数据目录](lib/recordings/) | 预览帧、录制流程和历史记录 |
| [android/](android/) | Android 原生入口、系统权限与构建配置 |
| [packages/reactive_ble_mobile/](packages/reactive_ble_mobile/) | 随项目提供的蓝牙插件，由 `pubspec.yaml` 通过本地路径加载 |
| [test/](test/) · [integration_test/](integration_test/) | 单元测试、组件测试和集成测试 |

## 从源码构建

请准备 Flutter SDK、JDK 17、Android SDK 与 Python 3。当前 [依赖锁文件](pubspec.lock) 要求 Flutter 3.38.4 或更高版本及 Dart `>=3.11.0 <4.0.0`。请保留 `packages/` 目录。Windows 下建议选择较短的工作路径，下面的克隆命令为该仓库启用长路径支持。

```bash
git clone -c core.longpaths=true --depth 1 https://github.com/Stouching-Robotics/Stouch-E-collector-android-app.git
cd Stouch-E-collector-android-app
flutter doctor
python build_android_release.py --lang zh
```

在使用 `python3` 的系统上，请将命令中的 `python` 替换为 `python3`。脚本会获取依赖、运行 `flutter test` 并在 `dist/` 输出 APK 和 SHA-256 校验文件。默认语言可通过 `--lang en` 改为英文。

仓库的 [Gradle 配置](android/app/build.gradle.kts) 默认使用本机调试签名。自行构建的 APK 可能无法覆盖安装下载版。需要分发自建版本时，请配置自己的签名。

[本版更新](CHANGELOG.md) · [采集 SDK](https://github.com/Stouching-Robotics/Stouch-E-collector-sdk) · [桌面采集客户端](https://github.com/Stouching-Robotics/Stouch-E-collector-pc-ui)
