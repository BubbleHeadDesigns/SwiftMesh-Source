//
//  RemoteCompanionCLIService.swift
//  SwiftMesh
//
//  Sends CLI commands to ANOTHER companion node (MeshCore v1.18+
//  `TXT_TYPE_CLI_COMMAND`) and collects its replies. The other node only runs
//  a command if it has granted this node the Remote CLI permission
//  (`ContactFlags.remoteCLI` in its contact record for us); otherwise it
//  queues the command as an ordinary message for its own user and sends no
//  reply, which is surfaced below as a hint after a timeout.
//
//  Replies come back as `TXT_TYPE_CLI_DATA` direct messages from that node.
//

import Foundation
import MeshCore
import Observation

@MainActor
@Observable
final class RemoteCompanionCLIService {
    struct CommandLogEntry: Identifiable {
        let id = UUID()
        let text: String
        let isOutgoing: Bool
    }

    private(set) var commandLog: [CommandLogEntry] = []
    private var activePrefix: Data?
    @ObservationIgnored private var session: MeshCoreSession?
    @ObservationIgnored private var replyTask: Task<Void, Never>?
    @ObservationIgnored private var replyCount = 0

    private static let noReplyTimeout: Duration = .seconds(20)

    func attach(session: MeshCoreSession) {
        self.session = session
        if let activePrefix { startListening(prefix: activePrefix) }
    }

    func detach() {
        replyTask?.cancel()
        replyTask = nil
        session = nil
    }

    /// Called while a console for `contact` is on screen. Replies from that
    /// node are routed here instead of into its chat thread.
    func beginSession(with contact: PersistedContact) {
        guard let key = Data(hexString: contact.publicKeyHex) else { return }
        let prefix = key.prefix(6)
        if activePrefix != Data(prefix) { commandLog.removeAll() }
        activePrefix = Data(prefix)
        startListening(prefix: Data(prefix))
    }

    func endSession() {
        replyTask?.cancel()
        replyTask = nil
        activePrefix = nil
    }

    /// Only CLI output belongs to the console. The remote node is a person's
    /// companion, so while the console is open they can still send ordinary
    /// DMs (including MECP emergency reports); those must reach the chat,
    /// not be swallowed because they share the console's sender prefix.
    func handlesReply(from senderPublicKeyPrefix: Data, textType: UInt8) -> Bool {
        guard let activePrefix, textType == TextType.cliData.rawValue else { return false }
        return senderPublicKeyPrefix.starts(with: activePrefix)
    }

    func sendCommand(_ text: String, to contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else {
            commandLog.append(CommandLogEntry(text: "Not connected.", isOutgoing: false))
            return
        }
        commandLog.append(CommandLogEntry(text: text, isOutgoing: true))
        let repliesBefore = replyCount
        do {
            _ = try await session.sendRemoteCLICommand(to: key, command: text)
        } catch {
            commandLog.append(CommandLogEntry(text: "Send failed: \(error.userMessage)", isOutgoing: false))
            return
        }
        try? await Task.sleep(for: Self.noReplyTimeout)
        guard !Task.isCancelled, replyCount == repliesBefore, activePrefix != nil else { return }
        commandLog.append(CommandLogEntry(
            text: "No reply. \(contact.advertisedName) may not have allowed Remote CLI for this node, may be out of range, or may be on firmware older than v1.18.",
            isOutgoing: false
        ))
    }

    private func startListening(prefix: Data) {
        guard let session else { return }
        replyTask?.cancel()
        replyTask = Task { [weak self] in
            let stream = await session.events(filter: .contactMessage(fromPrefix: prefix))
            for await event in stream {
                guard let self else { return }
                if case let .contactMessageReceived(msg) = event,
                   msg.textType == TextType.cliData.rawValue,
                   msg.senderPublicKeyPrefix.starts(with: prefix) {
                    self.replyCount += 1
                    self.commandLog.append(CommandLogEntry(text: msg.text, isOutgoing: false))
                }
            }
        }
    }
}
