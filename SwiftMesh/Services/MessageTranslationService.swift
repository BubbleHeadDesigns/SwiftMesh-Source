//
//  MessageTranslationService.swift
//  SwiftMesh
//
//  Optional, local-only message translation using Apple Intelligence. The
//  caller explicitly requests each translation; message content is never
//  uploaded or transmitted back across the mesh.
//

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum MessageTranslationError: Error, Sendable {
    case unavailable(String)

    var message: String {
        switch self {
        case let .unavailable(message): message
        }
    }
}

actor MessageTranslationService {
    static let shared = MessageTranslationService()

    func translate(_ text: String) async -> Result<String, MessageTranslationError> {
        // This service only ever checked system-level Apple Intelligence
        // availability, never the app's own AI opt-in — "Disable All AI
        // Features" (Settings → App Security) and "Enable Siri and
        // on-device analysis" (Settings → Mesh Analysis) are the same
        // underlying siriAnalysisEnabledKey, and translation silently
        // ignored it entirely, running with the kill switch on.
        guard UserDefaults.standard.bool(forKey: MeshLogStorage.siriAnalysisEnabledKey) else {
            return .failure(.unavailable("AI features are turned off. Enable them in Settings → App Security or Settings → Mesh Analysis to use translation."))
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.isAvailable else {
                return .failure(.unavailable("Apple Intelligence is unavailable or disabled on this device."))
            }
            let languageCode = Locale.current.language.languageCode?.identifier ?? "en"
            let destinationLanguage = Locale.current.localizedString(forLanguageCode: languageCode) ?? "the device's preferred language"
            let session = LanguageModelSession(
                model: model,
                instructions: "Translate MeshCore chat text accurately into \(destinationLanguage). Preserve callsigns, @mentions, URLs, radio values, frequencies, and technical identifiers exactly. Return only the translated message, with no commentary."
            )
            do {
                let response = try await session.respond(to: text)
                return .success(response.content)
            } catch {
                return .failure(.unavailable("On-device translation was unavailable. Try again after Apple Intelligence is ready."))
            }
        }
        #endif
        return .failure(.unavailable("This OS version does not support on-device translation."))
    }
}

/// Translations requested from a message's long-press menu, shown under
/// that bubble. Kept here (not in each bubble's @State) so the menu, which
/// lives in ChatDetailView, can start one and the bubble can show it.
@MainActor
@Observable
final class MessageTranslationStore {
    static let shared = MessageTranslationStore()

    enum State: Equatable {
        case translating
        case translated(String)
        case failed(String)
    }

    private(set) var states: [UUID: State] = [:]

    func translate(_ message: PersistedMessage) {
        let id = message.id
        let text = message.text
        guard !text.isEmpty, states[id] != .translating else { return }
        states[id] = .translating
        Task {
            switch await MessageTranslationService.shared.translate(text) {
            case let .success(translated): states[id] = .translated(translated)
            case let .failure(error): states[id] = .failed(error.message)
            }
        }
    }

    func dismiss(_ id: UUID) {
        states[id] = nil
    }
}
