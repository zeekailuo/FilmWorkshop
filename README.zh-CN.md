# 胶片工坊 · Film Workshop

[English](README.md) · [构建与测试](Docs/BUILD.md) · [已知问题](Docs/STATUS.md) · [许可证与致谢](NOTICE.md)

**在 iPhone 上完成拍摄、胶片冲洗和相纸印放。** 胶片工坊采用 SwiftUI 和 SpektraLab 的 C++20 / Metal 光谱引擎。原件与参数分开保存，选择胶片后可以使用推荐冲印组合，也可以手动更换相纸或直接扫描胶片。

**v0.1.0-alpha.1 源码预览版**　界面为简体中文。当前部署目标为 iOS 27.0。需要装有 Xcode 和 Metal 工具链的 Mac 自行编译。相机硬件能力与大图处理的内存表现仍需真机验证。

| 胶片与相纸 | 色轮 | 观片台 | 导出 |
| --- | --- | --- | --- |
| ![选择胶片](Docs/Screenshots/Grouped-Film-and-Print.png) | ![色轮](Docs/Screenshots/Edit-balance.png) | ![放大镜](Docs/Screenshots/Light-table-3x-loupe.png) | ![导出](Docs/Screenshots/Export-With-Grade.png) |

截图来自本项目的模拟器测试。测试场景由代码绘制，可从源码复现。

## 快速开始

~~~sh
git clone https://github.com/zeekailuo/FilmWorkshop.git
cd FilmWorkshop
python3 Scripts/verify-upstream.py
open FilmWorkshop.xcodeproj
~~~

1. 选择 FilmWorkshop 方案和 iOS 27 模拟器，按 ⌘R 运行。若要使用示例图片，在 Debug 的启动参数中加入 `--uitest-fixture`。移除此参数即可回到正常图库。
2. 打开「冲印房」，通过加号选择系统照片，或从文件导入。进入「冲洗 → 冲印」，按正负片和品牌选择胶片。
3. 调整显影、片边、颗粒与日期，在「编辑」中调整亮度、曲线与色彩。生成导出文件后，还需要选择存入相册、保存到文件或分享。
4. 安装到自己的 iPhone 时，使用自己的开发团队和唯一的 Bundle ID。不要把签名信息、个人照片或测试结果提交到仓库。

## 功能

- **相机**　先保存原件与配方，打开照片后再冲洗。焦段、变焦、曝光、对焦、白平衡和可用拍摄格式取决于设备。
- **图库**　支持收藏、筛选、排序、批量套用参数与最近删除。可以在观片台排列、放大查看多张照片，也可以生成接触印样。
- **输出**　支持 JPEG、HEIF、PNG、16 位 TIFF，提供色彩空间、拍摄信息和成片签名选项。片边可能扩大输出画布。
- **隐私**　应用在本机处理图片。若原件仅存在 iCloud，系统可能需要先下载。启用另存系统相册后，后续同步由系统照片设置决定。

[架构与数据存储](Docs/ARCHITECTURE.md) · [参与贡献](CONTRIBUTING.md) · [版本记录](CHANGELOG.md)

## 来源与许可

这是基于 [SpektraLab](https://github.com/JamesQiu2005/SpektraLab) 与 [spektrafilm](https://github.com/andreavolpato/spektrafilm) 的独立 iOS 移植项目。应用代码采用 [GPL-3.0-or-later](LICENSE)。原始胶片、相纸配置及印放 LUT 保留 CC BY-SA 4.0 许可。完整来源、适配说明与第三方许可见 [NOTICE.md](NOTICE.md)。
