import ApplicationServices
import Testing
@testable import TandemCore

@MainActor
final class CacheFixture {
    var now = ContinuousClock.now
    var reads = [pid_t]()
    var duringRead: (pid_t) -> Void = { _ in }
    lazy var cache = AXLiveCache(cachesUnobserved: true, now: { [unowned self] in now }, read: { [unowned self] pid in
        reads.append(pid)
        duringRead(pid)
        return snapshot(pid: pid, [])
    })
}

/// A window whose children have the given attributes. Fake AX elements need no permissions.
@MainActor func snapshot(pid: pid_t = 42, _ items: [UIAttributes]) -> AXLiveCache.Snapshot {
    let nodes = (0...items.count).map { AXUIElementCreateApplication(pid_t(60_000 + $0)) }
    let attributes = [UIAttributes(role: "AXWindow", title: "Document")] + items
    let tree = UITree(root: nodes[0],
                      attributes: { node in attributes[nodes.firstIndex { CFEqual($0, node) }!] },
                      children: { CFEqual($0, nodes[0]) ? Array(nodes.dropFirst()) : [] })
    return AXLiveCache.Snapshot(pid: pid, window: nodes[0], tree: tree)
}

@MainActor
struct AXLiveCacheTests {
    @Test func localTreesSkipRenderingWithoutChangingMaskingOrTargets() {
        let nodes = [UIAttributes(role: "AXWindow", title: "Form"),
                     UIAttributes(role: "AXTextField", value: Fake.openAI, focused: true),
                     UIAttributes(role: "AXMenuItem", title: "Save")]
        func tree(render: Bool, limit: Int = 160) -> UITree<Int> {
            UITree(root: 0, countLimit: limit, renderText: render, attributes: { nodes[$0] },
                   children: { $0 == 0 ? [1, 2] : [] })
        }
        let local = tree(render: false), inspection = tree(render: true)
        #expect(local.lines.isEmpty && local.text.isEmpty)
        #expect(inspection.text.contains("[REDACTED_API_KEY]"))
        #expect(inspection.text.contains(#"[e3] AXMenuItem "Save""#))
        #expect(local.masked == inspection.masked)
        #expect(local.elements == inspection.elements)
        #expect(local.descriptions == inspection.descriptions)
        let short = tree(render: false, limit: 2)
        #expect(short.incomplete && short.text.isEmpty)
        #expect(tree(render: true, limit: 2).text.hasPrefix("[UI tree truncated]"))
        let selection = FocusedSelection.read(in: local) { _ in NSRange(location: 4, length: 0) }
        #expect(selection == .range(NSRange(location: 4, length: 0)))
    }

    @Test func entriesExpireAfterTTL() async {
        let fixture = CacheFixture()
        _ = await fixture.cache.snapshot(for: 1)
        fixture.now += .milliseconds(1499)
        _ = await fixture.cache.snapshot(for: 1)
        #expect(fixture.reads == [1])
        fixture.now += .milliseconds(1)
        #expect(fixture.cache.cached(1) == nil)
        _ = await fixture.cache.snapshot(for: 1)
        #expect(fixture.reads == [1, 1])
    }

    @Test func focusAndWindowNotificationsInvalidateImmediately() async {
        let fixture = CacheFixture()
        for notification in AXLiveCache.immediate {
            _ = await fixture.cache.snapshot(for: 7)
            #expect(fixture.cache.cached(7) != nil)
            fixture.cache.handle(notification, pid: 7)
            #expect(fixture.cache.cached(7) == nil)
        }
        #expect(fixture.reads.count == AXLiveCache.immediate.count)
    }

    @Test func titleAndLayoutChangesInvalidateAfterDebounce() async {
        let fixture = CacheFixture()
        _ = await fixture.cache.snapshot(for: 3)
        _ = await fixture.cache.snapshot(for: 4)
        let started = ContinuousClock.now
        fixture.cache.handle(kAXLayoutChangedNotification, pid: 3)
        fixture.cache.handle(kAXTitleChangedNotification, pid: 3)
        #expect(fixture.cache.cached(3) != nil)
        let flush = fixture.cache.flush
        #expect(flush != nil)
        await flush?.value
        #expect(ContinuousClock.now - started >= .milliseconds(100))
        #expect(fixture.cache.cached(3) == nil)
        #expect(fixture.cache.cached(4) != nil)
        #expect(fixture.cache.flush == nil)
    }

    @Test func evictsLeastRecentlyUsedBeyond24Apps() async {
        let fixture = CacheFixture()
        for pid in pid_t(1)...24 { _ = await fixture.cache.snapshot(for: pid) }
        _ = await fixture.cache.snapshot(for: 1) // hit, now most recent
        _ = await fixture.cache.snapshot(for: 25)
        #expect(fixture.cache.cachedPIDs.count == 24)
        #expect(fixture.cache.cachedPIDs.contains(1))
        #expect(!fixture.cache.cachedPIDs.contains(2))
        #expect(fixture.reads.count == 25)
    }

    @Test func invalidationDuringTraversalIsNotCached() async {
        let fixture = CacheFixture()
        fixture.duringRead = { fixture.cache.invalidate($0) }
        #expect(await fixture.cache.snapshot(for: 9) != nil)
        #expect(fixture.cache.cached(9) == nil)
    }

    @Test func readsThroughWhenNotObserving() async {
        var reads = 0
        let cache = AXLiveCache(read: { pid in reads += 1; return snapshot(pid: pid, []) })
        _ = await cache.snapshot(for: 5)
        _ = await cache.snapshot(for: 5)
        #expect(reads == 2)
        #expect(cache.cachedPIDs.isEmpty)
    }

    @Test func invalidateAllAndStopObservingClear() async {
        let fixture = CacheFixture()
        _ = await fixture.cache.snapshot(for: 1)
        _ = await fixture.cache.snapshot(for: 2)
        fixture.cache.invalidate()
        #expect(fixture.cache.cached(1) == nil && fixture.cache.cached(2) == nil)
        fixture.cache.startObserving()
        fixture.cache.stopObserving()
        #expect(fixture.cache.cachedPIDs.isEmpty)
    }

    @Test func observersAttachLazilyOnDemandAndInvalidateOnActivation() async {
        var attached = [pid_t]()
        var detached = [pid_t]()
        let cache = AXLiveCache(capacity: 2, read: { snapshot(pid: $0, []) }, attach: { pid in
            attached.append(pid)
            return AXObservation { detached.append(pid) }
        })
        cache.startObserving()
        defer { cache.stopObserving() }

        // Starting observation and switching across unused apps attaches no observers.
        cache.handleActivation(10)
        cache.handleActivation(11)
        #expect(attached.isEmpty && cache.observedPIDs.isEmpty && cache.cachedPIDs.isEmpty)

        // First demand attaches once and caches the snapshot.
        _ = await cache.snapshot(for: 10)
        #expect(attached == [10] && cache.observedPIDs == [10] && cache.cached(10) != nil)

        // Reactivating a cached app invalidates its snapshot without re-attaching.
        cache.handleActivation(10)
        #expect(cache.cached(10) == nil && attached == [10] && cache.observedPIDs == [10])

        // Exceeding capacity detaches the evicted observer.
        _ = await cache.snapshot(for: 20)
        _ = await cache.snapshot(for: 30)
        #expect(attached == [10, 20, 30] && detached == [10] && cache.observedPIDs == [20, 30])
    }
}
