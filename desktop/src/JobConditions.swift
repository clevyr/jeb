// The system's answer to when background work may start (docs/design/connectors.md, 3.14): not while the Mac is going to sleep or asleep,
// in Low Power Mode, or at a serious or critical thermal state. The queue (JobQueue.swift, which declares the JobConditions
// protocol) only sees the protocol, so its test drives a fake; this file is AppKit and is not compiled into that test.

import AppKit

final class SystemConditions: JobConditions {
    /// Set from the queue's thread, read from notification threads; guarded by `lock`.
    var onChange: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onChange }
        set { lock.lock(); _onChange = newValue; lock.unlock() }
    }
    private var _onChange: (() -> Void)?
    private let lock = NSLock()
    private var asleep = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init() {
        let ws = NSWorkspace.shared.notificationCenter
        let nc = NotificationCenter.default
        add(ws, NSWorkspace.willSleepNotification) { [weak self] in self?.setAsleep(true) }
        add(ws, NSWorkspace.didWakeNotification) { [weak self] in self?.setAsleep(false) }
        add(nc, Notification.Name.NSProcessInfoPowerStateDidChange) { [weak self] in self?.fire() }
        add(nc, ProcessInfo.thermalStateDidChangeNotification) { [weak self] in self?.fire() }
    }

    deinit { for (c, o) in observers { c.removeObserver(o) } }

    private func add(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping () -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: nil) { _ in body() }))
    }

    private func setAsleep(_ value: Bool) {
        lock.lock(); asleep = value; lock.unlock()
        fire()
    }

    /// Reads the closure under the lock and calls it outside it.
    private func fire() { let f = onChange; f?() }

    var canStart: Bool {
        lock.lock(); let sleeping = asleep; lock.unlock()
        if sleeping { return false }
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled { return false }
        switch info.thermalState {
        case .serious, .critical: return false
        default: return true
        }
    }
}
