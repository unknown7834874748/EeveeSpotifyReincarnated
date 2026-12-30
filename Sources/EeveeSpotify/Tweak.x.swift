import Orion
import EeveeSpotifyC
import UIKit
import Foundation
import ObjectiveC.runtime

func writeDebugLog(_ message: String) {
    EeveeLog.write("[EeveeSpotify] " + message)
}

// Kept in the environment so Orion reinits in the same process don't restart the 30s auth window.
let tweakInitTime: Date = {
    if let existing = getenv("EEVEE_BOOT_TIME"),
       let interval = Double(String(cString: existing)) {
        return Date(timeIntervalSince1970: interval)
    }
    let now = Date()
    setenv("EEVEE_BOOT_TIME", "\(now.timeIntervalSince1970)", 1)
    return now
}()

func exitApplication() {
    UIControl().sendAction(#selector(URLSessionTask.suspend), to: UIApplication.shared, for: nil)
    Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in
        exit(EXIT_SUCCESS)
    }
}

struct PremiumBootstrapGroup: HookGroup { }
struct SpotifySessionResponsesGroup: HookGroup { }
struct PremiumUIHooksGroup: HookGroup { }

struct BasePremiumPatchingGroup: HookGroup { }

struct IOS14PremiumPatchingGroup: HookGroup { }
struct NonIOS14PremiumPatchingGroup: HookGroup { }
struct IOS14And15PremiumPatchingGroup: HookGroup { }
struct V91PremiumPatchingGroup: HookGroup { }
struct LatestPremiumPatchingGroup: HookGroup { }

func activateV91ServerSidedReminderIfAvailable() {
    guard ContentOffliningUIHelperImplementationModernHook.isAvailable else {
        writeDebugLog("[INIT] Server-sided download reminder unavailable on this 9.1.x build")
        return
    }

    LatestPremiumPatchingGroup().activate()
    writeDebugLog("[INIT] Activated server-sided download reminder for 9.1.x")
}

func activatePremiumPatchingGroup() {
    BasePremiumPatchingGroup().activate()
    
    if EeveeSpotify.hookTarget == .lastAvailableiOS14 {
        IOS14PremiumPatchingGroup().activate()
    }
    else if EeveeSpotify.hookTarget == .v91 {
        NonIOS14PremiumPatchingGroup().activate()
        activateStatefulPlayerCaptureIfAvailable()
        activateV91ServerSidedReminderIfAvailable()
        let trackRowsSel = Selector(("initWithViewURI:onDemandSet:onDemandTrialService:trackRowsEnabled:productState:"))
        if UIView.instancesRespond(to: trackRowsSel) {
            V91PremiumPatchingGroup().activate()
        }
    }
    else {
        NonIOS14PremiumPatchingGroup().activate()
        activateStatefulPlayerCaptureIfAvailable()
        
        if EeveeSpotify.hookTarget == .lastAvailableiOS15 {
            IOS14And15PremiumPatchingGroup().activate()
        }
        else {
            LatestPremiumPatchingGroup().activate()
        }
    }
}

// MARK: - Session protection activation
func activateSessionLogoutProtection(minimal: Bool) {
    func log(_ msg: String) {
        eeveeLog("[EeveeSpotify][SessionProtect] %@", msg)
    }

    @inline(__always)
    func classHasInstanceMethod(_ cls: AnyClass, _ sel: Selector) -> Bool {
        return class_getInstanceMethod(cls, sel) != nil
    }

    if minimal {
        if let cls = NSClassFromString("NSURLSessionTask"), classHasInstanceMethod(cls, #selector(URLSessionTask.resume)) {
            SessionLogoutNetworkHookGroup().activate()
            log("Activated URLSessionTask hooks (minimal)")
        } else {
            log("Skipped URLSessionTask hooks (missing selector)")
        }
        return
    }

    if let cls = NSClassFromString("SPTAuthSessionImplementation") {
        let required: [Selector] = [
            Selector(("logout")),
            Selector(("logoutWithReason:")),
            Selector(("callSessionDidLogoutOnDelegateWithReason:")),
            Selector(("logWillLogoutEventWithLogoutReason:")),
            Selector(("destroy")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutAuthHookGroup().activate()
            log("Activated auth hooks")
        } else {
            log("Skipped auth hooks (missing selector)")
        }
    } else {
        log("Skipped auth hooks (missing class SPTAuthSessionImplementation)")
    }

    if let cls = NSClassFromString("_TtC24Connectivity_SessionImpl18SessionServiceImpl") {
        let required: [Selector] = [
            Selector(("automatedLogoutThenLogin")),
            Selector(("userInitiatedLogout")),
            Selector(("sessionDidLogout:withReason:")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutConnectivityHookGroup().activate()
            log("Activated connectivity hooks")
        } else {
            log("Skipped connectivity hooks (missing selector)")
        }
    } else {
        log("Skipped connectivity hooks (missing class SessionServiceImpl)")
    }

    if let cls = NSClassFromString("ARTWebSocketTransport") {
        let required: [Selector] = [
            Selector(("webSocket:didReceiveMessage:")),
            Selector(("webSocket:didFailWithError:")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutAblyHookGroup().activate()
            log("Activated Ably hooks")
        } else {
            log("Skipped Ably hooks (missing selector)")
        }
    } else {
        log("Skipped Ably hooks (missing class ARTWebSocketTransport)")
    }

    if let cls = NSClassFromString("NSURLSessionTask"), classHasInstanceMethod(cls, #selector(URLSessionTask.resume)) {
        SessionLogoutNetworkHookGroup().activate()
        log("Activated URLSessionTask hooks")
    } else {
        log("Skipped URLSessionTask hooks (missing selector)")
    }
}

// MARK: - Bootstrap breadcrumbs
@inline(__always)
func eeveeBreadcrumb(_ label: String) {
    let path = NSTemporaryDirectory() + "eeveespotify_boot.txt"
    let ts = Date().description
    let line = "[\(ts)] \(label)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: path), let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

@inline(__always)
func eeveeEnvFlag(_ name: String) -> Bool {
    guard let v = getenv(name) else { return false }
    let s = String(cString: v).lowercased()
    return s == "1" || s == "true" || s == "yes" || s == "y"
}

private let pixieStartupLog: Void = {
    DispatchQueue.main.async {
        writeDebugLog("[INIT] \(EeveePixieStartupSummary())")
    }
}()

struct EeveeSpotify: Tweak {
    static let version = "7.6.0"
    static let buildNumber = "1"
    static let spotifyVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    static let repoSlug = GeneratedConfig.repoSlug
    
    static var hookTarget: VersionHookTarget {
        let version = spotifyVersion
        eeveeLog("[EeveeSpotify] Detected Spotify version: \(version)")
        return VersionHookTarget.forSpotifyVersion(version)
    }
    
    static func handleError(_ error: OrionHookError) {
        let description = error.description
        eeveeLog("[EeveeSpotify][OrionError] Hook activation failed (non-fatal): %@", description)
        writeDebugLog("[ORION ERROR] \(description)")
        eeveeBreadcrumb("Orion hook activation failed (continuing): \(description)")
    }

    init() {
        eeveeBreadcrumb("Tweak init() entered")
        _ = pixieStartupLog
        UserDefaults.hasPatchedBootstrap = false

        if eeveeEnvFlag("EEVEE_DISABLE_ALL") {
            eeveeBreadcrumb("EEVEE_DISABLE_ALL=1 -> returning without hooks")
            return
        }

        // Core Premium Spoofing
        activateEeveePremiumForce()
        activateNebulaAttributes()
        activateTelemetryBlock()

        // Pixie Companion & Local Playlist Downloads
        if NSClassFromString(LocalPlaylistDownloadHeaderHook.targetName) != nil {
            LocalPlaylistDownloadGroup().activate()
        }
        if pixieCompanionPresent {
            RemoteFlags.shared.force(["ios-feature-settings.enable_offline_listening_toggle": true], by: "Pixie")
            RemoteFlags.shared.force([
                "ios-feature-remotedownloads-ui.enable_remote_downloads": true,
                "ios-feature-remotedownloads-offline2.enable_manager": true,
                "ios-feature-remotedownloads-offline2.enable_all_devices": true,
            ], by: "Pixie remote downloads")
        }
        activatePixieAuthenticationCapture()

        // Remote Flags, Rating Block & Ad/Upsell Blocking
        activateRemoteFlags()
        activateRatingPromptBlock()
        activateEeveeAdBlockerExtended()
        activateUpsellPopupBlocker()
        activateUpsellServiceBlocker()
        activateClientMessagingPlatformBlocker()

        if NSClassFromString("HUBViewModelBuilderImplementation") != nil {
            AdBlockerGroup().activate()
        }

        // Session Logout Protection
        if EeveeSpotify.hookTarget == .v91 {
            activateSessionLogoutProtection(minimal: true)
        } else {
            activateSessionLogoutProtection(minimal: false)
        }

        // Premium Patching (Always active, Settings UI & Do Not Patch option removed)
        if EeveeSpotify.hookTarget == .v91 {
            PremiumBootstrapGroup().activate()

            if let hub = NSClassFromString("HUBViewModelBuilderImplementation"),
               class_getInstanceMethod(hub, Selector(("addJSONDictionary:"))) != nil {
                PremiumUIHooksGroup().activate()
            }

            activateV91ServerSidedReminderIfAvailable()
            return
        }

        activatePremiumPatchingGroup()
    }
}
