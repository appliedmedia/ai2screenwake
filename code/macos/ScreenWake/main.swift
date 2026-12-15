// main.swift Copyright (c) 2026:AndrewC. All Rights Reserved. Do Not Distribute.
import AppKit

// A logged cancellation can revoke native setup even after admission.
final class SetupDelivery: @unchecked Sendable {
    private enum State {
        case pending, admitted, cancelled
    }

    private let lock = NSLock()
    private var state: State = .pending

    func cancel() {
        lock.withLock { state = .cancelled }
    }

    func begin() -> Bool {
        lock.withLock {
            guard state == .pending else { return false }
            state = .admitted
            return true
        }
    }

    var isCancelled: Bool { lock.withLock { state == .cancelled } }
}

final class ObservedMenu: NativeObserver, @unchecked Sendable {
    @MainActor private weak var controller: MenuBarController?
    @MainActor private var pending: (text: [String: String], flags: [String: Bool], setup: SetupDelivery?)?
    @MainActor var onTermination: (() -> Void)?
    @MainActor var onTerminationRejected: (() -> Void)?
    private let deliveryLock = NSLock()
    private var setupDelivery: SetupDelivery?

    @MainActor
    func attach(_ controller: MenuBarController) {
        self.controller = controller
        if let pending {
            self.pending = nil
            controller.render(text: pending.text, flags: pending.flags, setup: pending.setup)
        }
    }

    @MainActor
    func receive(text: [String: String], flags: [String: Bool], setup: SetupDelivery? = nil) {
        if flags["terminate"] == true {
            onTermination?()
        } else {
            if flags["termination_failed"] == true { onTerminationRejected?() }
            if let controller {
                controller.render(text: text, flags: flags, setup: setup)
            } else {
                pending = (text, flags, setup)
            }
        }
    }

    func observed(text: [String: String], flags: [String: Bool]) {
        deliveryLock.lock()
        if flags["cancel_setup"] == true {
            setupDelivery?.cancel()
            setupDelivery = nil
            deliveryLock.unlock()
            return
        }
        if flags["open_setup"] == true {
            setupDelivery?.cancel()
            setupDelivery = SetupDelivery()
        }
        let setup = flags["setup_visible"] == true ? setupDelivery : nil
        deliveryLock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.receive(text: text, flags: flags, setup: setup)
        }
    }
}

@MainActor
final class ScreenWakeApplication: NSObject, NSApplicationDelegate {
    private var host: NativeHost?
    private var controller: MenuBarController?
    private var observer: ObservedMenu?
    private var terminationApproved = false
    private var terminationPending = false
    private let reply: @MainActor (Bool) -> Void

    init(reply: @escaping @MainActor (Bool) -> Void = { NSApplication.shared.reply(toApplicationShouldTerminate: $0) }) {
        self.reply = reply
        super.init()
    }

    func cancelTermination() {
        if terminationPending {
            terminationPending = false
            reply(false)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let observer = ObservedMenu()
            observer.onTermination = { [weak self] in self?.finishTermination() }
            observer.onTerminationRejected = { [weak self] in self?.cancelTermination() }
            let host = try NativeHost(observer: observer)
            self.host = host
            self.observer = observer
            do {
                let controller = try MenuBarController(
                    assets: Bundle.main.resourceURL, emit: { host.emit(intent: $0) },
                    terminate: { [weak self] in self?.finishTermination() }
                )
                observer.attach(controller)
                self.controller = controller
            } catch {
                host.emit(intent: .rendererFailed)
                host.emit(intent: .quit)
            }
        } catch {
            // The generated constructor throws only before host admission; normal
            // owner/resource failures are bus-observed and rendered in the menu.
            fputs("AI2ScreenWake host startup failed: \(error)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationApproved { return .terminateNow }
        controller?.suspendStatusHoverForQuit()
        terminationPending = true
        host?.emit(intent: .quit)
        return .terminateLater
    }

    func finishTermination() {
        controller?.suspendStatusHoverForQuit()
        terminationApproved = true
        if terminationPending {
            reply(true)
        } else {
            NSApplication.shared.terminate(nil)
        }
    }
}

MainActor.assumeIsolated {
#if SCREENWAKE_CONTRACT_TESTS
do {
    guard CommandLine.arguments.count == 2 ||
          (CommandLine.arguments.count == 3 &&
           ["--installer-only", "--status-hover-only", "--log-window-only"].contains(CommandLine.arguments[2])) else {
        throw MenuContractFailure.failed("contract harness requires the canonical asset directory")
    }
    let assets = URL(fileURLWithPath: CommandLine.arguments[1])
    switch CommandLine.arguments.dropFirst(2).first {
    case "--installer-only":
        try runInstallerWindowContracts(assets: assets)
    case "--status-hover-only":
        try runStatusHoverContracts(assets: assets)
    case "--log-window-only":
        try runLogWindowContract(assets: assets)
    default:
        try runMenuBarContracts(assets: assets)
    }
} catch {
    fputs("AI2ScreenWake AppKit contract failed: \(error)\n", stderr)
    exit(EXIT_FAILURE)
}
#else
if CommandLine.arguments.dropFirst().elementsEqual(["--build-info"]) {
    do {
        let data = try JSONSerialization.data(withJSONObject: ["version": buildVersion(), "stamp": buildStamp()], options: [.sortedKeys])
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
        exit(EXIT_SUCCESS)
    } catch {
        fputs("AI2ScreenWake build identity could not be encoded: \(error)\n", stderr)
        exit(EXIT_FAILURE)
    }
}
let application = NSApplication.shared
let applicationDelegate = ScreenWakeApplication()
application.delegate = applicationDelegate
application.setActivationPolicy(.accessory)
application.run()
#endif
}
// end main.swift
