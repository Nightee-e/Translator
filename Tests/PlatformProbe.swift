import Foundation
import Speech
import Translation
import Vision

@main struct PlatformProbe {
    static func main() async {
        setbuf(stdout, nil)
        if !CommandLine.arguments.contains("--translation-only") {
        print("SpeechTranscriber.isAvailable = \(SpeechTranscriber.isAvailable)")
        for id in ["en-US", "zh-CN"] {
            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier:id))
            if let locale {
                let module = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
                print("\(id): \(await AssetInventory.status(forModules:[module]))")
            } else { print("\(id): unsupported") }
        }
        }
        if CommandLine.arguments.contains("--speech-only") { return }
        let en = Locale.Language(identifier:"en-US"), zh = Locale.Language(identifier:"zh-CN")
        let state = await LanguageAvailability().status(from: en, to: zh)
        print("Apple Translation English→Chinese: \(state)")
        if state == .installed {
            do {
                let session = TranslationSession(installedSource: en, target: zh)
                let result = try await session.translate("Measure the voltage across the working electrode.")
                print("Offline translation: \(result.targetText)")
            } catch { print("Offline translation failed: \(error.localizedDescription)") }
        } else { print("Offline translation not tested: language assets not installed or unavailable.") }
    }
}
