import DeskTabsCore
import Foundation
import IOKit
import os

/// Raw trackpad touch frames from MultitouchSupport, delivered on that framework's own thread.
final class TouchSource: @unchecked Sendable {
    var onFrame: (@Sendable (TouchFrame) -> Void)? {
        get { state.withLock { $0.onFrame } }
        set { state.withLock { $0.onFrame = newValue } }
    }

    private typealias ContactCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32,
                                                        Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFMutableArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer?, ContactCallback) -> Void
    private typealias DeviceCall = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias Dimensions = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>,
                                                   UnsafeMutablePointer<Int32>) -> Int32

    private struct Symbols {
        let createList: CreateList, register: Register, start: DeviceCall
        let unregister: Register?, stop: Stop?, dimensions: Dimensions?
    }

    private struct State {
        var onFrame: (@Sendable (TouchFrame) -> Void)?
        var surfaces: [Int: CGSize] = [:]
        var active: Int?
        var activeFingers = 0
        var activeLast: TimeInterval = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private var devices: CFMutableArray?
    private var symbols: Symbols?
    private var loggedFailure = false

    private static let running = OSAllocatedUnfairLock<TouchSource?>(initialState: nil)
    private static let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
    private static let recordStride = 96, stateOffset = 20, xOffset = 32, yOffset = 36
    private static let maxTouches: Int32 = 32
    private static let silence: TimeInterval = 0.1
    private static let defaultSurface = (width: Int32(12480), height: Int32(7680))

    var isRunning: Bool { devices != nil }

    @discardableResult func start() -> Bool {
        if isRunning { return true }
        guard let symbols = symbols ?? Self.load() else { return failed("MultitouchSupport could not be loaded") }
        self.symbols = symbols
        guard let devices = symbols.createList()?.takeRetainedValue(), CFArrayGetCount(devices) > 0 else {
            return failed("no multitouch devices")
        }
        var surfaces: [Int: CGSize] = [:]
        for device in Self.devices(in: devices) {
            var w: Int32 = 0, h: Int32 = 0
            if symbols.dimensions?(device, &w, &h) == nil || w <= 0 || h <= 0 { (w, h) = Self.defaultSurface }
            surfaces[Int(bitPattern: device)] = CGSize(width: Self.points(w), height: Self.points(h))
        }
        self.devices = devices
        state.withLock { [surfaces] in $0.surfaces = surfaces }
        Self.running.withLock { $0 = self }
        for device in Self.devices(in: devices) {
            symbols.register(device, Self.callback)
            _ = symbols.start(device, 0)
        }
        log.notice("touch source started on \(surfaces.count, privacy: .public) device(s)")
        return true
    }

    func stop() {
        guard let devices, let symbols else { return }
        Self.running.withLock { if $0 === self { $0 = nil } }
        for device in Self.devices(in: devices) {
            symbols.unregister?(device, Self.callback)
            _ = symbols.stop?(device)
        }
        self.devices = nil
        state.withLock { $0.surfaces = [:]; $0.active = nil; $0.activeFingers = 0 }
    }

    private func failed(_ reason: String) -> Bool {
        if !loggedFailure { log.error("touch source: \(reason, privacy: .public); tab swipe is off") }
        loggedFailure = true
        return false
    }

    private static func load() -> Symbols? {
        guard let handle = dlopen(path, RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, _: T.Type) -> T? { dlsym(handle, name).map { unsafeBitCast($0, to: T.self) } }
        guard let createList = symbol("MTDeviceCreateList", CreateList.self),
              let register = symbol("MTRegisterContactFrameCallback", Register.self),
              let start = symbol("MTDeviceStart", DeviceCall.self) else { return nil }
        return Symbols(createList: createList, register: register, start: start,
                       unregister: symbol("MTUnregisterContactFrameCallback", Register.self),
                       stop: symbol("MTDeviceStop", Stop.self),
                       dimensions: symbol("MTDeviceGetSensorSurfaceDimensions", Dimensions.self))
    }

    private static func devices(in list: CFArray) -> [UnsafeMutableRawPointer] {
        (0..<CFArrayGetCount(list)).compactMap { CFArrayGetValueAtIndex(list, $0).map { UnsafeMutableRawPointer(mutating: $0) } }
    }

    private static func points(_ hundredthsOfMM: Int32) -> CGFloat { CGFloat(hundredthsOfMM) / 100 / 25.4 * 72 }

    private static let callback: ContactCallback = { device, touches, count, timestamp, _ in
        running.withLock { $0 }?.handle(device: device, touches: touches, count: count, time: timestamp)
        return 0
    }

    private func handle(device: UnsafeMutableRawPointer?, touches: UnsafeMutableRawPointer?, count: Int32, time: Double) {
        let key = Int(bitPattern: device)
        guard let surface = state.withLock({ $0.surfaces[key] }) else { return }
        let n = touches == nil ? 0 : Int(min(max(count, 0), Self.maxTouches))
        var fingers = 0, sumX: CGFloat = 0, sumY: CGFloat = 0
        for i in 0..<n {
            let record = touches! + i * Self.recordStride
            let touchState = record.loadUnaligned(fromByteOffset: Self.stateOffset, as: Int32.self)
            guard touchState == 3 || touchState == 4 else { continue }
            fingers += 1
            sumX += CGFloat(record.loadUnaligned(fromByteOffset: Self.xOffset, as: Float.self))
            sumY += CGFloat(record.loadUnaligned(fromByteOffset: Self.yOffset, as: Float.self))
        }
        let now = ProcessInfo.processInfo.systemUptime
        let (onFrame, handover) = state.withLock { [fingers] s -> ((@Sendable (TouchFrame) -> Void)?, Bool) in
            var handover = false
            if let active = s.active, active != key {
                guard fingers > s.activeFingers || now - s.activeLast > Self.silence else { return (nil, false) }
                handover = true
            }
            s.active = fingers == 0 ? nil : key
            s.activeFingers = fingers
            s.activeLast = now
            return (s.onFrame, handover)
        }
        guard let onFrame else { return }
        if handover { onFrame(TouchFrame(fingers: 0, x: 0, y: 0, time: time)) }
        let x = fingers == 0 ? 0 : sumX / CGFloat(fingers) * surface.width
        let y = fingers == 0 ? 0 : (1 - sumY / CGFloat(fingers)) * surface.height
        onFrame(TouchFrame(fingers: fingers, x: x, y: y, time: time))
    }
}

/// Calls `onChange` on main when a multitouch trackpad connects or disconnects.
@MainActor
final class MultitouchDeviceWatcher {
    static let serviceClass = "AppleMultitouchDevice"
    static let settleDelay: TimeInterval = 1.5

    var onChange: (() -> Void)?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pending: DispatchWorkItem?

    var isWatching: Bool { !iterators.isEmpty }

    func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            MultitouchDeviceWatcher.drain(iterator)
            guard let refcon else { return }
            MainActor.assumeIsolated { Unmanaged<MultitouchDeviceWatcher>.fromOpaque(refcon).takeUnretainedValue().changed() }
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, kind, IOServiceMatching(Self.serviceClass), callback, refcon,
                                                   &iterator) == KERN_SUCCESS else {
                log.error("touch source: cannot watch for trackpads connecting")
                continue
            }
            Self.drain(iterator)
            iterators.append(iterator)
        }
    }

    func stop() {
        pending?.cancel(); pending = nil
        for iterator in iterators { IOObjectRelease(iterator) }
        iterators = []
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.onChange?() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    private nonisolated static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }
}
