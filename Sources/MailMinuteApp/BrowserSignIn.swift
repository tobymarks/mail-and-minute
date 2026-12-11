import AppKit
import AuthenticationServices

enum BrowserSignInError: LocalizedError {
    case unavailable
    var errorDescription: String? { "macOS konnte das Anmeldefenster von Microsoft nicht öffnen. Versuche es erneut." }
}

/// Shows Microsoft's sign-in page in the system web authentication session. Password, multifactor prompts and
/// existing browser sign-ins stay with Microsoft and the browser; the app only receives the callback URL.
@MainActor
final class BrowserSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// Returns the callback URL. Throws `CancellationError` when the person closes the window or the task is cancelled.
    func authenticate(_ url: URL, callbackScheme: String) async throws -> URL {
        try Task.checkCancellation()
        session?.cancel()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let completion = Completion(continuation)
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
                    if let callback {
                        completion.finish(.success(callback))
                    } else if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        completion.finish(.failure(error))
                    } else {
                        completion.finish(.failure(CancellationError()))
                    }
                }
                session.presentationContextProvider = self
                self.session = session
                if !session.start() { completion.finish(.failure(BrowserSignInError.unavailable)) }
            }
        } onCancel: {
            Task { @MainActor in self.session?.cancel() }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible } ?? ASPresentationAnchor()
    }
}

/// Resumes the continuation once, whichever of the completion handler and a failed start reports first.
private final class Completion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?

    init(_ continuation: CheckedContinuation<URL, Error>) { self.continuation = continuation }

    func finish(_ result: Result<URL, Error>) {
        let pending = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
