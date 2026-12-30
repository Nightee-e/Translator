import Foundation

// Probe the installed Apple provider directly. Never use the settings, Keychain,
// cloud transport or translation cache of the running application.
@main struct PlatformProbe {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        let arguments = CommandLine.arguments
        if arguments.contains("--speech-only") {
            await reportSpeechModels()
            return
        }

        var failed = false
        for direction in Direction.allCases {
            print("Testing Apple \(direction.rawValue): \(OfflineSample(direction).source)")
            do {
                let result = try await LocalDiagnostics.translation(direction)
                print("PASS: \(direction.rawValue) · \(result)")
            } catch {
                print("FAIL: \(direction.rawValue) · \(error.localizedDescription)")
                failed = true
            }
        }
        do { print("PASS: \(try await LocalDiagnostics.professionalTerms())") }
        catch { print("FAIL: \(error.localizedDescription)"); failed = true }
        if !arguments.contains("--translation-only") { await reportSpeechModels() }
        if failed { exit(1) }
    }

    private static func reportSpeechModels() async {
        for direction in Direction.allCases {
            print("\(direction.sourceLocale): \(await LocalDiagnostics.speechStatus(direction))")
        }
    }
}
