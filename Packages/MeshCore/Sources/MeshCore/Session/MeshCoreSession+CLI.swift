import Foundation

public extension MeshCoreSession {
  /// Runs an extensible text CLI command on the directly connected companion.
  /// Firmware v1.18 and later supports arbitrary registered CLI commands.
  func runCLICommand(_ command: String) async throws -> String {
    try await sendAndWaitWithError(
      PacketBuilder.runCLICommand(command),
      matching: { event in
        if case let .cliReply(reply) = event { return reply }
        return nil
      },
      errorMatcher: Self.deviceErrorMatcher
    )
  }
}
