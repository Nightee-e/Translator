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

## 连续双语字幕的设计参考

构建号 15 仍使用系统语音识别和本地翻译。以下项目用于对照设计。本轮未复制上游代码、引入运行依赖或下载模型权重。

- [Whisper-Streaming](https://github.com/ufal/whisper_streaming) 通过相邻迭代的共同部分确认内容。本项目用连续识别草稿中的稳定汉字判断英文近音结果是否需要再等一轮。草稿本身不会进入定稿历史。
- [WhisperKit 的 AudioStreamTranscriber](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Audio/AudioStreamTranscriber.swift) 区分已确认与待确认片段。本项目按输入分别保存待比较的英文短片段和多语结果，用音频时间对齐夹杂的单词。
- [sherpa 的端点判断](https://github.com/k2-fsa/sherpa/blob/master/docs/source/python/streaming_asr/endpointing.rst) 综合使用停顿及语段时长。本项目还比较停顿期间的能量波动，给持续讲话保留上限。
- [SimulEval](https://github.com/facebookresearch/SimulEval) 提供同传评测工具。本项目在实际时间线上分别统计首译、末译与参考文本匹配程度，未使用官方评测器或其比赛计分口径。

评测脚本沿用 [FLEURS](https://huggingface.co/datasets/google/fleurs) 和 [ASCEND](https://huggingface.co/datasets/CAiRE/ASCEND) 的官方测试集，按验收记录中的版本在本地抽样。仓库只包含评测代码与汇总结果。没有分发录音和转录。

## 构建号 16 的离线语音复核

- [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) 的官方识别模型和 [MLX 量化版](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-4bit) 采用 Apache-2.0。选用 1.7B 四位量化版，固定版本 `78a389c776a5483b2d0d4ea5494e11012e0d6159`。对照为 [0.6B 四位版](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-4bit)，版本 `313d850181767edf09f00a9c289becca70e58cd0`。两组权重均使用 Hugging Face 的 LFS SHA-256 核对。仓库不重新分发权重。本机词表由对应模型的字节级 BPE 词表转换得到，转换脚本及输出摘要见安装程序。
- [MLX](https://github.com/ml-explore/mlx) 0.33.0 采用 MIT。取 PyPI 的 [mlx-metal](https://pypi.org/project/mlx-metal/0.33.0/) macOS 26 arm64 构建，使用其头文件、libmlx、libjaccl 和 Metal 库。本机编译 C++ 推理程序，运行时不依赖 Python。该二进制库的最低部署版本为 26.2。保留 [MLX 许可](ThirdPartyLicenses/MLX.txt) 及 [Apache-2.0 文本](ThirdPartyLicenses/Apache-2.0.txt)。同时按 [MLX 依赖说明](https://github.com/ml-explore/mlx/blob/v0.33.0/ACKNOWLEDGMENTS.md) 保留 [PocketFFT、metal-cpp 版权及许可](ThirdPartyLicenses/MLX-Dependencies.txt)。
- 本地 C++ 推理实现参考 [antirez/qwen-asr](https://github.com/antirez/qwen-asr/tree/924694251d9e0f18e5d86bbd06aa3ab5f870002d) 中的模型结构、提示 token 及声学特征处理，保留其 [MIT 许可](ThirdPartyLicenses/qwen-asr.txt)。本项目直接使用 MLX 算子实现短语识别，限制最大帧数、生成长度及排队数量。
- 还查阅了 [FireRedASR2S](https://github.com/FireRedTeam/FireRedASR2S) 和 [Fun-ASR](https://github.com/QwenAudio/Fun-ASR) 的公开结果。公开报告中的语料、硬件和流式限制不同，本机仅对两个 Qwen3-ASR 规格做同批识别对照。未集成另外两家的代码或权重。
- 纯本机语音复核与百炼云翻译相互独立。辅助进程只读本地模型和匿名管道，使用禁止联网的沙箱。只有用户启动自动字幕才接收应用的音频。评测时使用相同网络限制，不申请音频设备或读取用户词表。

## 项目许可

项目尚未选定整体许可证。已移植代码保留上游版权及许可声明。第三方许可文本见 [ThirdPartyLicenses](ThirdPartyLicenses/)，目录同时收录了尚未引入的候选依赖。
