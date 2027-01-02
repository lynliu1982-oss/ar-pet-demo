# AR Pet Demo

原生 SwiftUI、ARKit 和 RealityKit 应用。请在支持 ARKit 的 iPhone 上允许相机权限，扫描水平面，点击放置。语音控制需要麦克风和语音识别权限，可在应用内关闭。

- 点击顶部菜单切换金毛和史宾格。两只狗共用名字、指令解析、摇杆、寻路、召回、陪伴和捡球逻辑。
- 金毛使用 18 个 USDZ 和 20 段骨骼动作。史宾格使用自己的行走、跑步、坐站和进食片段，叼球时用进食片段，叫声复用音频。史宾格没有单独的趴卧或张嘴动画，不使用金毛骨骼动作库。
- 修改设置后，请在真机验证语音端点、切换时停止旧动作、智能寻路开关、离开已扫描区域后的召回，以及陪伴、抚摸、捡球的性能和相机流畅性。编译通过无法替代这些检查。

## 开发与验证

从本仓库最新 main 创建分支，经 PR 验证后合并。请保留构建 24 和合并史宾格的构建 26 两条历史。不要把其他应用的发布脚本、签名文件或源码包放入本仓库。

在装有 Xcode 和 XcodeGen 2.44.1 的 macOS 上，从仓库根目录执行以下命令。

```bash
bash scripts/test-swift.sh
unzip -oq Assets-part1.zip
unzip -oq Assets-part2.zip
xcodegen generate
```

XcodeGen 前置脚本从 Assets-part3.zip 提取史宾格，校验并生成金毛、骨骼动作库、贴图、叫声和图标。打开 ARPetDemo.xcodeproj 调试。CI 在合并请求和 main 上跑 7 组 Swift 测试、模拟器 Debug 和无签名设备 Release 编译，并用 scripts/verify-bundle.py 检查应用身份、构建号、权限说明及 50 个资源路径。

## 发布

本仓库的 ar-pet-testflight.yml 仅接受手动选择 main 并明确启用 publish。它先对同一提交复用无签名验证，通过后检查远端主线、应用和资源，在最终上传前再次核对主线。发布前确认 project.yml 使用未被 Apple 占用的递增构建号。日常 PR、推送及 build.yml 不签名、不上传、不发邀请。

## 资源来源

- [Golden Retriever by Grab3D](https://grab3d.com/models/animals/golden-retriever/)（CC0 1.0）。原作者披露使用 Meshy 和 Blender。保留 46 关节骨骼与纹理。
- [Mesh2Motion](https://github.com/Mesh2Motion/mesh2motion-app/tree/main/static/assets/fox/animations) 动作来源及授权见 MotionData/catalog.json。
- 史宾格来自用户提供的带骨骼 GLB，含 46 个关节。原始模型 476,868 三角面，经 Blender 简化到 104,893 三角面，使用 1024 贴图。起坐过渡从坐下片段提取。
- [Large Dog Barking by Sheyvan](https://freesound.org/people/Sheyvan/sounds/522921/)（CC0）。两次叫声经过剪辑及变调。
