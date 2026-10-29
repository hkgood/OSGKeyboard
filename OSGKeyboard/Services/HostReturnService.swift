// HostReturnService.swift
// OSGKeyboard · Main App
//
// Opens a whitelisted host-app URL after a cold-start Flow handoff.
//
// No `canOpenURL` pre-check: iOS caps `LSApplicationQueriesSchemes` at 50
// entries (already spent) and the whitelist is far larger. `open` needs no
// declaration and reports failure through its completion instead.

import OSGKeyboardShared
import UIKit

enum HostReturnService {
    /// Result of one return attempt. Callers retry on everything except `.opened`.
    enum Outcome: String {
        /// iOS reported the host app was actually opened.
        case opened
        /// No usable return target (host not recorded, or not in the whitelist).
        case noTarget
        /// A target exists but iOS refused / failed to open it.
        case openFailed
    }

    /// Attempts to return to the pending host app and waits for iOS's *real*
    /// answer. Clears the pending bundle id only when the open succeeded, so a
    /// failed attempt can be retried with the same target.
    ///
    /// Re-reads the App Group first: the keyboard process wrote the target (and
    /// may still be late-binding it), so a cached value here can be stale.
    @MainActor
    static func openPendingHost() async -> Outcome {
        FlowSessionBridge.reloadFromDisk()
        let bundleId = FlowSessionBridge.pendingHostBundleId()
        guard let entry = HostAppURLRegistry.lookup(bundleId: bundleId),
              let url = entry.returnURL else {
            logReturn(bundleId: bundleId, outcome: Outcome.noTarget.rawValue)
            return .noTarget
        }
        let success = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            UIApplication.shared.open(url, options: [:]) { opened in
                continuation.resume(returning: opened)
            }
        }
        let outcome: Outcome = success ? .opened : .openFailed
        logReturn(bundleId: bundleId, outcome: outcome.rawValue)
        if success {
            FlowSessionBridge.clearPendingHostBundleId()
        }
        return outcome
    }

    @MainActor
    static func pendingHostEntry() -> HostAppEntry? {
        HostAppURLRegistry.lookup(bundleId: FlowSessionBridge.pendingHostBundleId())
    }

    private static func logReturn(bundleId: String?, outcome: String) {
        #if DEBUG
        HostBundleProbeLog.append(event: "return", bundleId: bundleId, detail: outcome)
        #endif
    }
}
