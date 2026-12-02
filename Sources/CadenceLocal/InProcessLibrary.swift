import Foundation
import CadenceLibrary
import CadenceRemote
import CadenceServer

/// A library on this device, read through a `RemoteLibraryClient` as if it
/// were a paired Mac's.
///
/// The server answers only this process. It is given a key made up for its
/// lifetime, which the client carries; nothing else can reach it, so the key
/// is never stored and there is no pairing.
public enum InProcessLibrary {

    /// A client for `library`, served by a `LibraryServer` in this process.
    ///
    /// - Parameters:
    ///   - name: What the library is called where a Mac's name would show.
    ///   - serverVersion: Reported in each answer, as a Mac reports its
    ///     release.
    ///   - cache: As for a paired Mac: keeps browse answers so a screen can
    ///     show them at once while the store is read again.
    public static func client(
        library: SQLiteLibraryStore, artwork: DiskArtworkStore? = nil,
        name: String, serverVersion: String,
        cache: RemoteMetadataCache? = nil,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> RemoteLibraryClient {
        let key = UUID().uuidString + UUID().uuidString
        let deviceID = UUID()
        let server = LibraryServer(
            configuration: .init(serverVersion: serverVersion),
            authenticator: FixedKeyAuthenticator(key: key, deviceID: deviceID),
            library: library, artwork: artwork)
        // Never dialled: the transport ignores the address. It only has to
        // make a valid URL for the client to put the request in.
        let credentials = RemoteCredentials(
            server: RemoteServer(host: "localhost", port: 1, fingerprint: "in-process", name: name),
            apiKey: key, deviceID: deviceID.uuidString)
        return RemoteLibraryClient(
            credentials: credentials,
            transport: InProcessTransport(server: server, temporaryDirectory: temporaryDirectory),
            cache: cache)
    }
}
