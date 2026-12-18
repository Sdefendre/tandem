import AppKit
import ApplicationServices

// Push-invalidated cache of the front window's accessibility tree, so local commands can
// resolve labels without a fresh traversal. Architecture inspired by wrong-nebula/glide (MIT).
//
// Everything runs on the main actor: AX observers deliver on the main run loop and the
// executor and router are main-actor bound. Only the traversal itself runs off the main actor.
@MainActor
public final class AXLiveCache {
    public static let shared = AXLiveCache()

    /// AX references are immutable; a snapshot is built off the main actor and then only read.
    struct Snapshot: @unchecked Sendable {
        let pid: pid_t
        let window: AXUIElement
        let tree: UITree<AXUIElement>
        let menu: [String]
    }

    nonisolated static let immediate = [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
                            kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
                            kAXUIElementDestroyedNotification]
    nonisolated static let debounced = [kAXTitleChangedNotification, kAXLayoutChangedNotification]

    private struct Entry {
        var snapshot: Snapshot?
        var stamp = ContinuousClock.Instant.now
        var generation = 0
    }

    private let ttl: Duration
    private let debounce: Duration
    private let capacity: Int
    private let cachesUnobserved: Bool
    private let now: @MainActor () -> ContinuousClock.Instant
    private let read: @MainActor (pid_t) async -> Snapshot?
    private var entries = [pid_t: Entry]()
    private var order = [pid_t]() // least recently used first
    private var dirty = Set<pid_t>()
    private(set) var flush: Task<Void, Never>?
    private var observations = [pid_t: AXObservation]()
    private var activation: Activation?

    init(ttl: Duration = .milliseconds(1500), debounce: Duration = .milliseconds(100), capacity: Int = 24,
         cachesUnobserved: Bool = false,
         now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
         read: @escaping @MainActor (pid_t) async -> Snapshot? = { await AXLiveCache.live($0) }) {
        self.ttl = ttl
        self.debounce = debounce
        self.capacity = capacity
        self.cachesUnobserved = cachesUnobserved
        self.now = now
        self.read = read
    }

    deinit {
        // Tear down on the main run loop, where callbacks fire, so no refcon outlives its observer.
        let observations = observations, activation = activation
        DispatchQueue.main.async {
            observations.values.forEach { $0.detach() }
            activation.map { NSWorkspace.shared.notificationCenter.removeObserver($0.token) }
        }
    }

    // MARK: Cache

    var cachedPIDs: Set<pid_t> { Set(entries.keys) }

    func cached(_ pid: pid_t) -> Snapshot? {
        guard let entry = entries[pid], let snapshot = entry.snapshot, now() - entry.stamp < ttl else { return nil }
        return snapshot
    }

    /// A fresh cached snapshot, or a new traversal of the app's focused window.
    func snapshot(for pid: pid_t) async -> Snapshot? {
        // Without push invalidation (e.g. the CLI) only the TTL would bound staleness, so read through.
        guard activation != nil || cachesUnobserved else { return await read(pid) }
        touch(pid)
        if let hit = cached(pid) { return hit }
        let generation = entries[pid]?.generation, started = now()
        guard let fresh = await read(pid) else { return nil }
        // Never store a partial (cancelled) traversal or one that raced an invalidation.
        if !Task.isCancelled, entries[pid]?.generation == generation {
            entries[pid]?.snapshot = fresh
            entries[pid]?.stamp = started
        }
        return fresh
    }

    func frontmost() async -> Snapshot? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else { return nil }
        return await snapshot(for: pid)
    }

    /// Speculatively traverses the front window, e.g. while the user is still dictating.
    public func warmFrontmost() {
        Task { _ = await frontmost() }
    }

    func invalidate(_ pid: pid_t? = nil) {
        for key in pid.map({ [$0] }) ?? Array(entries.keys) {
            entries[key]?.snapshot = nil
            entries[key]?.generation += 1
        }
    }

    func handle(_ notification: String, pid: pid_t) {
        guard Self.debounced.contains(notification) else { return invalidate(pid) }
        dirty.insert(pid)
        guard flush == nil else { return }
        flush = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard let self, !Task.isCancelled else { return }
            let pids = dirty
            dirty = []
            flush = nil
            pids.forEach { self.invalidate($0) }
        }
    }

    private func touch(_ pid: pid_t) {
        if entries[pid] == nil {
            entries[pid] = Entry()
        } else {
            order.removeAll { $0 == pid }
        }
        order.append(pid)
        if activation != nil, observations[pid] == nil { observations[pid] = attachObserver(pid) }
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries[evicted] = nil
            observations.removeValue(forKey: evicted)?.detach()
        }
    }

    // MARK: Observing

    public func startObserving() {
        guard activation == nil else { return }
        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .processIdentifier, pid != getpid() else { return }
            MainActor.assumeIsolated {
                self?.invalidate(pid)
                self?.touch(pid)
            }
        }
        activation = Activation(token: token)
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() { touch(pid) }
    }

    public func stopObserving() {
        activation.map { NSWorkspace.shared.notificationCenter.removeObserver($0.token) }
        activation = nil
        observations.values.forEach { $0.detach() }
        observations = [:]
        flush?.cancel()
        flush = nil
        dirty = []
        entries = [:]
        order = []
    }

    func attachObserver(_ pid: pid_t) -> AXObservation? {
        var created: AXObserver?
        guard AXIsProcessTrusted(), AXObserverCreate(pid, axCallback, &created) == .success, let observer = created
        else { return nil }
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passRetained(Refcon(cache: self, pid: pid))
        for name in Self.immediate + Self.debounced {
            AXObserverAddNotification(observer, app, name as CFString, refcon.toOpaque())
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        return AXObservation(observer: observer, app: app, refcon: refcon)
    }

    // MARK: Live traversal

    nonisolated static func live(_ pid: pid_t) async -> Snapshot? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let window = AXReader.element(app, kAXFocusedWindowAttribute)
                ?? AXReader.element(app, kAXMainWindowAttribute) else { return nil }
        let tree = UITree(root: window, attributes: AXReader.attributes, children: { AXReader.children($0) })
        return Snapshot(pid: pid, window: window, tree: tree, menu: menuTitles(app))
    }

    /// Menu bar item titles, flattened through one level of submenus.
    nonisolated static func menuTitles(_ app: AXUIElement) -> [String] {
        guard let bar = AXReader.element(app, kAXMenuBarAttribute) else { return [] }
        var titles = [String]()
        func visit(_ node: AXUIElement, _ depth: Int) {
            for child in AXReader.children(node) where depth < 4 && titles.count < 400 && !Task.isCancelled {
                if let title = AXReader.read(child, kAXTitleAttribute) as? String, !title.isEmpty { titles.append(title) }
                visit(child, depth + 1)
            }
        }
        visit(bar, 0)
        return titles
    }
}

/// The observer's refcon. Retained by its `AXObservation` and released only after the run-loop
/// source is removed on the main thread, so a callback can never see a freed pointer.
@MainActor
final class Refcon {
    weak var cache: AXLiveCache?
    let pid: pid_t
    init(cache: AXLiveCache, pid: pid_t) {
        self.cache = cache
        self.pid = pid
    }
}

/// AX and CF references here are only used on the main thread; `detach` must run there.
struct AXObservation: @unchecked Sendable {
    let observer: AXObserver
    let app: AXUIElement
    let refcon: Unmanaged<Refcon>

    func detach() {
        dispatchPrecondition(condition: .onQueue(.main))
        for name in AXLiveCache.immediate + AXLiveCache.debounced {
            AXObserverRemoveNotification(observer, app, name as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        refcon.release()
    }
}

private struct Activation: @unchecked Sendable {
    let token: any NSObjectProtocol
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ name: CFString,
                        _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let box = Unmanaged<Refcon>.fromOpaque(refcon).takeUnretainedValue()
    let notification = name as String
    MainActor.assumeIsolated { box.cache?.handle(notification, pid: box.pid) }
}
