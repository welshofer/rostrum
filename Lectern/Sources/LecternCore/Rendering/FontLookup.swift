#if canImport(CoreText)
import CoreText
import Foundation

/// The one place Lectern asks CoreText for a font by name.
///
/// The first time a process asks, CoreText calls the system's font service and
/// waits. When every thread Swift concurrency has is in that call at the same
/// moment, the answer never arrives and they all wait forever, so names are
/// looked up one at a time.
enum FontLookup {
    private static let lock = NSLock()

    static func oneAtATime<Font>(_ lookup: () -> Font) -> Font {
        lock.lock()
        defer { lock.unlock() }
        return lookup()
    }
}
#endif
