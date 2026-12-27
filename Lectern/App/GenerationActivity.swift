import Foundation
#if os(iOS)
import UIKit
#endif

/// Holds the device awake while a deck is being written.
///
/// Generation is a paid request that can run for minutes without a touch. An
/// iPhone that locks, or a Mac that sleeps, drops the connection, and the retry
/// sends the same paid request again.
@MainActor
struct GenerationActivity {
    /// Starts holding, and returns the closure that lets go.
    let begin: () -> () -> Void

    static let system = GenerationActivity {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = true
        return { UIApplication.shared.isIdleTimerDisabled = false }
        #else
        let token = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Writing a presentation")
        return { ProcessInfo.processInfo.endActivity(token) }
        #endif
    }
}
