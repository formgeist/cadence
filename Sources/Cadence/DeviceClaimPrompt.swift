import AppKit
import CadenceServer

/// The question asked on the Mac when a paired device vouches for a new one,
/// such as an Apple TV: who wants in, and who vouched. Nothing pairs until
/// the user answers yes here.
@MainActor
enum DeviceClaimPrompt {

    /// Answers true only for "Allow". Cancelling the task, which is what
    /// happens when the time to answer runs out, takes the question away and
    /// answers false.
    static func ask(_ request: DeviceClaims.Request) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Let “\(request.deviceName)” use your library?"
        alert.informativeText = "“\(request.voucherName)” asked to add it. If you don't know "
            + "this device, choose Don't Allow. You can remove it later in Settings › Sharing."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        // Default is the safe answer, so Return alone never lets a device in.
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        NSApp.activate()

        return await withTaskCancellationHandler {
            alert.runModal() == .alertFirstButtonReturn && !Task.isCancelled
        } onCancel: {
            Task { @MainActor in NSApp.abortModal() }
        }
    }
}
