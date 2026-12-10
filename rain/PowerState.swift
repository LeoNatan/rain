//
//  PowerState.swift
//  rain
//
//  Is the Mac running on battery, or in Low Power Mode? With "Save energy on battery"
//  on, the screen saver then draws at 30 frames per second and renders at 75 % of the
//  display's resolution: about half the GPU work or less, and hard to tell apart.
//

import Foundation
#if os(macOS)
import IOKit.ps
#endif
import Metal

enum PowerState {
    /// Fraction of the display's resolution used while saving energy.
    static let economyScale: CGFloat = 0.75

    /// The same on a weak GPU, where economy is always on.
    static let weakGPUScale: CGFloat = 0.65

    /// Intel's integrated graphics (UHD, Iris) have a fraction of an Apple GPU's power:
    /// Rain runs there in economy all the time (30 fps, fewer pixels, fewer drops).
    static func isWeakGPU(_ device: MTLDevice?) -> Bool {
        guard let device else { return false }
        return device.name.localizedCaseInsensitiveContains("intel")
    }

    private static var cached = false
    private static var checkedAt: TimeInterval = -1_000

    /// On battery or in Low Power Mode; re-checked at most every few seconds.
    static var constrained: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if now - checkedAt > 5 {
            checkedAt = now
            cached = ProcessInfo.processInfo.isLowPowerModeEnabled || onBattery()
        }
        return cached
    }

    /// Forces the next `constrained` to look again (e.g. after the option changed).
    static func invalidate() { checkedAt = -1_000 }

    private static func onBattery() -> Bool {
        #if os(macOS)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
        #else
        return false                         // iPhone and iPad: Low Power Mode alone; Apple TV: always plugged in
        #endif
    }
}
