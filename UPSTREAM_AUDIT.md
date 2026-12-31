# 候选上游审查记录（2026-12-28）

只针对读取到的 LICENSE 文件和声明初步核验；这不是依赖级/版本级完整合规审计，也不意味着整个仓库的每个素材、模型、发布包或商标都可直接商用。完整 license 文本存于 ThirdPartyLicenses/；尚未使用的许可证仅作为核验记录。未将任何上游品牌、图标、截图或界面作为本产品资产。

| 仓库 | LICENSE 内容实际读取 | LICENSE blob SHA | 项目状态 |
|---|---|---|---|
| https://github.com/BA7IEE/TextFlow | MIT · David (BA7IEE) 2026 | 12fa998315847ab474581c806a7a7f7b5d07db1d | 候选；源代码未复用 |
| https://github.com/tisfeng/SelectedTextKit | MIT · tisfeng 2024 | 1b22a38f1b287dffc7191dda8c760d001db32901 | 固定候选 5f9b1a49b7b9aa16a972cfcf5db29117c3a0deb8；可选适配，未编译 |
| https://github.com/ShinoKana/audicap | MIT · ShinoKana 2026 | a4b9f5e4861cd24cbb9bdcf6ef0a099f4f374c32 | 捕获配置、PCM 提取及转换已移植并标记来源 |
| https://github.com/hoobnn/verelay | MIT · hoobnn 2026 | d743fe2a83c38fe002e4cd141f47431ed452e949 | 当前 Xcode 工程部署目标 27.0（project.pbxproj blob bf3e6923d665d06594b2bd2b2ebefe13c2e2ed82），需挑选可向 macOS 26 移植的路由组件 |
| https://github.com/eigenlux-ai/interline-translator | MIT · Eigenlux 2026 | 86e075c2bd39f0db131e67a05bb5785aa0330d72 | 目前自研最小 Chrome 扩展；完整 Interline 尚未迁移 |
| https://github.com/FluidInference/FluidAudio | Apache-2.0 | 261eeb9e9f8b2b4b0d119366dda99c6fd7d35c64 | 暂未引入 |
| https://github.com/tisfeng/AXSwift | MIT · Tyler Mandry 2017 | 7f74f6036feeb40cc4691ad4b8033bd91f1d2ebc | SelectedTextKit 传递依赖，实际解析版本待核查 |
| https://github.com/jordanbaird/KeySender | MIT · Jordan Baird 2022 | 8e88112aefb8fc1f1cfeffc52d22de2f8d34c962 | 同上 |

## 已移植源码

- Audicap `AudicapApp.swift` blob `548d96481afc13ccd77b6de2955c50cb8ff8b483`：ScreenCaptureKit 配置和 CMSampleBuffer PCM 拷贝方法。
- Audicap `Recognizer.swift` blob `c95bfd3a7168d20abfe6f411400dc3c0b3217b82`：音频格式转换及有界音频输入思路。每个来源独立管理取消和采集周期，按自动识别或固定方向使用两条或一条语言流。没有引入 Audicap 录音、自动释放语言资源或云端纠错。
- 对应实现位于 Sources/Translator/Audio.swift，已附来源说明。保留许可原文至 app bundle 的 Resources/ThirdPartyLicenses。

## 依赖与模型风险

SelectedTextKit 的 Package.swift（blob 2dfd80e8d0badf6d32a029dc46560aff42ad6b9c）使用 AXSwift >=0.3.6 和 KeySender >=0.0.5。实际解析版本必须审查，不将默认分支 LICENSE 自动推广给任意版本。
FluidAudio 的默认 SwiftPM manifest（blob 7ddaf065d3ea1e86cf1e0f96f7be56fd7a6d5e98）包括预编译 NemoTextProcessing xcframework、FastClusterWrapper、MachTaskSelfWrapper 和资源目标；若只启用说话人区分，需要审查新版 traits 是否可排除无关语音合成依赖。
FluidAudio 声纹相关权重的许可证分开审查：
- https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/main/NOTICE.md
- https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/main/LICENSE
- https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/main/PROVENANCE.md

模型仓库明确属于混合许可范围；CC-BY-4.0 声明仅覆盖 NOTICE 指定 Community-1 生成物，不能直接覆盖旧版模型或其他模型。暂未下载、分发任何模型，待固定具体 artifact、revision、校验哈希、归属和署名义务后再添加。声纹须主动同意注册，可删除且默认仅本地。说话人 diarization 无法替代重叠音源分离。

## 麦克风自动处理的设计参考

- [FluidAudio 的分段说明](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/VAD/Segmentation.md) 和 [Silero VAD 的分段实现](https://github.com/snakers4/silero-vad/blob/master/src/silero_vad/utils_vad.py) 介绍了语音起止使用不同阈值、保留短停顿以及限制长段的处理方式。
- [WebRTC 的增益控制](https://webrtc.googlesource.com/src/+/lkgr/modules/audio_processing/agc2/adaptive_digital_gain_controller.h) 说明了语音电平、噪声和峰值对增益的约束。
- [Apple 的远场提示](https://developer.apple.com/documentation/speech/dictationtranscriber/contenthint/farfield) 用于麦克风的英文听写模块。[SpeechAnalyzer.finalize](https://developer.apple.com/documentation/speech/speechanalyzer/finalize%28through%3A%29) 用于请求指定时间前的定稿。

构建号 14 的麦克风处理使用本项目独立编写的 Swift 代码和系统框架。按约 10 毫秒的音频帧统计能量，使用自适应阈值判断停顿。以上开源项目仅作设计参考，未复制实现、接入运行库或下载第三方权重。此处没有运行 Silero 或 FluidAudio 的神经网络。

## 项目许可

项目尚未选定整体许可证。已移植代码保留上游版权及许可声明。第三方许可文本见 [ThirdPartyLicenses](ThirdPartyLicenses/)，目录同时收录了尚未引入的候选依赖。
