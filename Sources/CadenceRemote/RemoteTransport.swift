import Foundation

/// How `RemoteLibraryClient` gets an answer to a request.
///
/// For a paired Mac that is `PinnedSession`: TLS to one pinned certificate.
/// A library kept on the device itself is answered by the same server code
/// running in process, with no network at all (`InProcessTransport`, in
/// CadenceLocal). The client builds the same requests and reads the same
/// answers either way, so every screen works over both.
///
/// Implementations throw `RemoteError`, or `CancellationError` when the
/// enclosing task was cancelled. An answer with an error status is returned,
/// not thrown: reading the protocol's error out of it is the client's job.
public protocol RemoteTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)

    /// The body saved to a temporary file, which the caller must move or
    /// delete.
    func download(for request: URLRequest) async throws -> (URL, HTTPURLResponse)

    /// Called once the client is gone. Cancels whatever is still under way.
    func invalidate()
}

extension PinnedSession: RemoteTransport {}
