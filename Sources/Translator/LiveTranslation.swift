import Foundation

/// Each editor or speech lane owns a single worker. Read the newest input at
/// each tick, so a continuous stream cannot indefinitely delay its first result.
@MainActor final class LiveTranslation {
    private struct Request {
        let text: String
        let direction: Direction
        let spoken: Bool
        let display: (Result<TranslationResult, Error>) -> Void
    }

    private var pending: Request?
    private var worker: Task<Void, Never>?

    func cancel() {
        pending = nil
        worker?.cancel()
        worker = nil
    }

    func submit(_ text: String, direction: Direction, spoken: Bool, engine: Engine,
                display: @escaping (Result<TranslationResult, Error>) -> Void) {
        pending = Request(text: text, direction: direction, spoken: spoken, display: display)
        guard worker == nil else { return }
        worker = Task { @MainActor [weak self] in
            while let sample = self?.pending {
                // Large pastes should settle before starting a full document pass.
                let delay = sample.text.utf8.count > 1200 ? 430 : (sample.spoken ? 65 : 180)
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard !Task.isCancelled, let item = self?.pending else { return }
                self?.pending = nil
                let result: Result<TranslationResult, Error>
                do {
                    let value = try await engine.preview(item.text, direction: item.direction, spoken: item.spoken)
                    result = .success(value)
                } catch { result = .failure(error) }
                guard !Task.isCancelled else { return }
                if let newer = self?.pending {
                    guard case .success = result, newer.direction == item.direction,
                          newer.text.hasPrefix(item.text) else { continue }
                }
                item.display(result)
            }
            if !Task.isCancelled { self?.worker = nil }
        }
    }
}
