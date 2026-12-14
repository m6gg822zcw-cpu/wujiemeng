import Foundation
import Network
import NIOCore
import NIOPosix
import NIOSSH
import os

struct ResearchAddress: Codable, Equatable {
    var host = ""
    var port = 22
    var fingerprint = ""
    var user = "wujie-web"

    var ssh: InferenceConnection {
        var cfg = InferenceConnection()
        cfg.host = host
        cfg.port = port
        cfg.fingerprint = fingerprint
        cfg.user = user
        return cfg
    }
    func checked() throws -> Self {
        var address = self
        address.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        address.fingerprint = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.host.isEmpty, address.host.count < 256,
              !address.host.contains(where: { $0.isWhitespace || "/@?#".contains($0) }),
              (1...65535).contains(port),
              address.fingerprint.range(of: #"^SHA256:[a-zA-Z0-9+/]{43}$"#, options: .regularExpression) != nil else {
            throw StudioError("请填写 SSH 主机、端口和完整的 SHA256 主机指纹")
        }
        return address
    }
}

struct ResearchRoute: Equatable, Sendable {
    let port: UInt16
    let password: String
    var mediaPort: UInt16? = nil
    var samples: ResearchRoute {
        ResearchRoute(port:mediaPort ?? port, password:password)
    }
    var configuration: ProxyConfiguration {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
        proxy.allowFailover = false
        proxy.applyCredential(username: "research", password: password)
        return proxy
    }
}

// The proxy sees CONNECT authorities only. Native image requests additionally use a
// dedicated loopback port. No TLS decryption, URL logging, or third-party proxy.
enum ResearchLane: Int, CaseIterable, Sendable {
    case web, media, extra

    static func isImageHost(_ target: String) -> Bool {
        let host = String(target.lowercased().split(separator: ":").first ?? "")
        guard let label = host.split(separator: ".").first else { return false }
        return ["img","image","images","thumb","thumbs","pbs","i","media"].contains(String(label))
            || (host.hasSuffix(".donmai.us") && label.hasPrefix("cdn"))
            || host.hasSuffix(".mm.bing.net")
            || String(label).range(of: #"^(?:img|image|pic|thumb|cdnimg)\d{1,3}$"#, options:.regularExpression) != nil
    }

    static func select(media: Bool, width: Int, primary: Int, secondary: Int) -> Self {
        guard media else { return .web }
        return width > 1 && primary > secondary ? .extra : .media
    }
}

// Ignore repeated reports of the same path. A return on the same interface
// after loss of service still needs a fresh transport check.
struct ResearchPathState {
    private var last:String?
    private var interrupted=false
    mutating func observe(_ path:String?) -> Bool {
        guard let path else { interrupted=true;return false }
        defer { last=path; interrupted=false }
        return interrupted || (last != nil && last != path)
    }
}

// Keep the three parent connections and all their children confined to one NIO
// event loop. Snapshots contain numbers and fixed messages, never destinations.
final class ResearchTunnel: @unchecked Sendable {
    struct Counters: Sendable {
        var accepted = 0
        var denied = 0
        var failure = ""
        var connected = false
        var forwarded = false
        var verified = [String: Int]()
        var readyLinks = 0
        var activeStreams = 0
        var mediaStreams = 0
        var mediaOpens = 0
        var queueDepth = 0
        var reconnects = 0
        var slowUntil: TimeInterval = 0
        var channelMS: Int?
        var sampledAt: TimeInterval = 0
        var received: UInt64 = 0
        var bytesPerSecond = 0
        var lastTransfer: TimeInterval = 0
        var lastEvent = "等待检索"
        private var epoch: TimeInterval?
        private var subtotal = 0

        mutating func observeChannel(_ ms: Int, now: TimeInterval) {
            channelMS = max(1, ms)
            sampledAt = now
            if ms >= 550 { slowUntil = now + 12 }
        }
        mutating func receive(_ bytes: Int, now: TimeInterval) {
            guard bytes > 0 else { return }
            if epoch == nil || now - lastTransfer > 2.5 {
                epoch = now
                subtotal = 0
                bytesPerSecond = 0
            }
            lastTransfer = now
            received &+= UInt64(bytes)
            subtotal += bytes
            let dt = now - (epoch ?? now)
            if dt >= 0.8 {
                bytesPerSecond = Int(Double(subtotal) / dt)
                epoch = now
                subtotal = 0
            }
        }
        func rate(at now: TimeInterval) -> Int {
            guard now - lastTransfer < 2.5 else { return 0 }
            if bytesPerSecond == 0, let epoch, now - epoch >= 0.8 {
                return Int(Double(subtotal) / (now - epoch))
            }
            return bytesPerSecond
        }
        func width(at now: TimeInterval) -> Int {
            let recent = now - sampledAt < 18 ? channelMS : nil
            let speed = rate(at: now)
            if now < slowUntil || (recent ?? 0) >= 350 || (speed > 0 && speed < 48*1024) { return 1 }
            if let ms = recent, ms < 160, speed >= 192*1024 { return 3 }
            return 2
        }
        var imageLimit: Int { width(at: ProcessInfo.processInfo.systemUptime) }

        mutating func record(_ response: String, target: String) {
            if response.hasPrefix("HTTP/1.1 200 ") {
                accepted += 1
                failure = ""
                if NodeTestSite.allCases.contains(where: { $0.authority == target }),
                   response.lowercased().contains("\r\nx-wujie-node: 1\r\n") {
                    verified[target, default: 0] += 1
                }
            } else if response.hasPrefix("HTTP/1.1 403 ") {
                denied += 1
                failure = "节点拒绝了该目标地址"
            } else {
                failure = "服务器连接目标网站失败"
            }
        }
    }

    private final class Link {
        let lane: ResearchLane
        let future: EventLoopFuture<Channel>
        var tcp = false
        var ready = false
        var lastOK: TimeInterval = 0
        var lastDelivery: TimeInterval = 0
        var consecutiveMisses=0
        var probeID=0
        var pathChanged=false
        var probe: Scheduled<Void>?
        var idle: Scheduled<Void>?
        var users = 0
        var active = 0
        init(_ lane: ResearchLane, _ future: EventLoopFuture<Channel>) {
            self.lane = lane
            self.future = future
        }
    }

    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let loop = ResearchTunnel.group.next()
    private let config: InferenceConnection
    private let identity: NIOSSHPrivateKey
    private let password = UUID().uuidString
    private let stats = OSAllocatedUnfairLock(initialState: Counters())
    private var listeners = [Channel]()
    private var links = [ResearchLane:Link]()
    private var recovering = Set<ResearchLane>()
    private var clients = [ObjectIdentifier: Channel]()
    private var queue = [ConnectReader]()
    private var startingMedia = 0
    private var backgroundSince: TimeInterval?
    private var grace: Scheduled<Void>?
    private let pathMonitor=NWPathMonitor()
    private var pathState=ResearchPathState()
    private var changedWhileAsleep=false
    private var stopped = false
    private var sleeping = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var counters: Counters { stats.withLock { $0 } }

    init(_ address: ResearchAddress) throws {
        config = try address.checked().ssh
        identity = try InferenceSSH.deviceKey(create: false)
    }

    private func listen(media: Bool) async throws -> UInt16 {
        let credential = Data(("research:" + password).utf8).base64EncodedString()
        let channel = try await ServerBootstrap(group: Self.group)
            .childChannelInitializer { [weak self] local in
                guard let self, !self.stopped, !self.sleeping, self.clients.count < 40 else { return local.close() }
                self.clients[ObjectIdentifier(local)] = local
                local.closeFuture.whenComplete { [weak self] _ in
                    self?.clients[ObjectIdentifier(local)] = nil
                }
                return local.pipeline.addHandler(ConnectReader(self, credential: credential, media: media))
            }.bind(host: "127.0.0.1", port: 0).get()
        return try await loop.submit {
            guard !self.stopped, let port = channel.localAddress?.port, port > 0 else {
                channel.close(promise: nil)
                throw StudioError("无法启动手机上的节点连接")
            }
            self.listeners.append(channel)
            return UInt16(port)
        }.get()
    }

    func start() async throws -> ResearchRoute {
        do {
            let page = try await listen(media:false)
            let samples = try await listen(media:true)
            try Task.checkCancellation()
            pathMonitor.pathUpdateHandler = { [weak self] path in
                guard let self else { return }
                let names=path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map { $0.name }.sorted()
                let key:String? = path.status == .satisfied ? names.joined(separator:","):nil
                self.loop.execute {
                    if self.pathState.observe(key) { self.networkChanged() }
                }
            }
            pathMonitor.start(queue:DispatchQueue(label:"wujie.research.path"))
            return ResearchRoute(port:page, password:password, mediaPort:samples)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        loop.execute {
            self.stopped = true
            self.pathMonitor.cancel()
            self.grace?.cancel()
            self.grace = nil
            for listener in self.listeners { listener.close(promise:nil) }
            self.listeners.removeAll()
            self.disconnect()
        }
    }

    // No background keepalive. A short app switch can reuse the authenticated
    // channels. iOS may freeze timers, so elapsed time is also checked on resume.
    func suspend() {
        loop.execute {
            guard !self.stopped, self.backgroundSince == nil else { return }
            self.backgroundSince = self.now
            self.grace = self.loop.scheduleTask(in:.seconds(20)) { [weak self] in
                guard let self, self.backgroundSince != nil else { return }
                self.sleeping = true
                self.disconnect()
            }
        }
    }

    func resume() {
        loop.execute {
            guard !self.stopped, let left = self.backgroundSince else { return }
            self.grace?.cancel()
            self.grace = nil
            self.backgroundSince = nil
            if !self.sleeping && self.now - left >= 20 { self.disconnect() }
            self.sleeping = false
            if self.changedWhileAsleep {
                self.changedWhileAsleep=false
                self.networkChanged()
            } else { self.checkLiveLinks() }
        }
    }

    private func networkChanged() {
        guard !stopped else { return }
        guard backgroundSince == nil, !sleeping else { changedWhileAsleep=true;return }
        penalty("网络已切换，重新核验 SSH")
        stats.withLock { $0.channelMS=nil }
        for link in Array(links.values) {
            if link.users==0 {
                retire(link,recover:link.ready)
            } else {
                // Do not interrupt a download that survived a network handoff.
                link.pathChanged=true
                link.probe?.cancel()
                link.probe=nil
                link.probeID+=1
            }
        }
        checkLiveLinks()
    }

    #if DEBUG
    func simulateNetworkChange() { loop.execute { self.networkChanged() } }
    func simulateMediaLoss() {
        loop.execute { self.links[.media]?.future.whenSuccess { $0.close(promise:nil) } }
    }
    #endif

    func checkLatency() {
        loop.execute {
            guard !self.stopped, self.backgroundSince == nil else { return }
            self.checkLiveLinks()
        }
    }

    private func disconnect() {
        queue.removeAll()
        for channel in Array(clients.values) { channel.close(promise: nil) }
        for link in Array(links.values) { retire(link, recover:link.ready) }
        update()
    }

    private func update() {
        let ready = links.values.filter { $0.ready }.count
        let tcp = links.values.contains { $0.tcp }
        let streams = links.values.reduce(0) { $0 + $1.active }
        let media = streams - (links[.web]?.active ?? 0)
        stats.withLock {
            $0.connected = tcp
            $0.forwarded = ready > 0
            $0.readyLinks = ready
            $0.activeStreams = streams
            $0.mediaStreams = media
            $0.queueDepth = queue.count
        }
    }

    private func retire(_ link: Link, recover: Bool) {
        guard links[link.lane] === link else { return }
        links[link.lane] = nil
        link.idle?.cancel()
        link.idle = nil
        link.probe?.cancel()
        link.probe = nil
        if recover && !stopped { recovering.insert(link.lane) }
        link.future.whenSuccess { if $0.isActive { $0.close(promise:nil) } }
        update()
    }

    private func scheduleIdle(_ link: Link) {
        guard link.users == 0, links[link.lane] === link, link.lane != .web else { return }
        link.idle?.cancel()
        link.idle = loop.scheduleTask(in:.seconds(35)) { [weak self, weak link] in
            guard let self, let link, link.users == 0 else { return }
            self.retire(link, recover:false)
        }
    }

    private func connection(_ lane: ResearchLane) -> Link {
        if let present = links[lane] { return present }
        let future = ClientBootstrap(group: loop).connectTimeout(.seconds(9))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let auth = TunnelAuth(self.config, self.identity)
                    let ssh = NIOSSHHandler(role:.client(.init(userAuthDelegate:auth, serverAuthDelegate:auth)),
                                            allocator:channel.allocator, inboundChildChannelInitializer:nil)
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(NodeErrors(self))
                }
            }.connect(host:config.host, port:config.port)
        let link = Link(lane, future)
        links[lane] = link
        future.whenFailure { [weak self,weak link] _ in
            guard let self, let link else { return }
            self.retire(link, recover:false)
        }
        future.whenSuccess { [weak self,weak link] channel in
            guard let self, let link, self.links[lane] === link else { channel.close(promise:nil); return }
            link.tcp = true
            self.update()
            channel.closeFuture.whenComplete { [weak self,weak link] _ in
                guard let self, let link, self.links[lane] === link else { return }
                if link.ready { self.penalty("SSH 已中断，按需重连") }
                self.retire(link, recover:link.ready)
            }
        }
        return link
    }

    private func penalty(_ hint: String) {
        let until = now + 12
        stats.withLock { $0.slowUntil = until; $0.lastEvent = hint }
    }

    fileprivate func failure(_ message: String) {
        stats.withLock { $0.failure = message }
    }

    private func didOpen(_ link: Link, since start: TimeInterval, reused: Bool) {
        let elapsed = Int((now - start) * 1000)
        let reconnected = recovering.remove(link.lane) != nil
        link.ready = true
        link.lastOK = now
        link.consecutiveMisses=0
        link.pathChanged=false
        stats.withLock {
            if reconnected { $0.reconnects += 1 }
            if reused { $0.observeChannel(elapsed, now:link.lastOK) }
            $0.lastEvent = reconnected ? "SSH 已恢复" : "通道正常"
        }
        update()
    }

    // A probe opens and immediately closes a direct-tcpip child to the existing
    // loopback relay. It never sends a search, URL, cookie or authentication header.
    private func checkLiveLinks() {
        if links[.web] == nil { _ = connection(.web) }
        for link in Array(links.values) where link.lane == .web || link.ready {
            probe(link, retry:true)
        }
    }

    private func probe(_ link: Link, retry: Bool) {
        guard link.probe == nil, links[link.lane] === link, !stopped, backgroundSince == nil else { return }
        let began = now
        let reused = link.ready
        link.probeID+=1
        let ticket=link.probeID
        link.probe = loop.scheduleTask(in:.seconds(reused ? 5 : 11)) { [weak self,weak link] in
            guard let self, let link,link.probeID==ticket else { return }
            self.probeFailed(link, since:began, retry:retry)
        }
        link.future.whenComplete { [weak self,weak link] result in
            guard let self, let link, self.links[link.lane] === link,link.probeID==ticket else { return }
            do {
                let parent = try result.get()
                let openedChild = try self.forward(parent) { child in child.eventLoop.makeSucceededFuture(()) }
                openedChild.whenComplete { [weak self,weak link] opened in
                    if case .success(let child) = opened { child.close(promise:nil) }
                    guard let self, let link, self.links[link.lane] === link, link.probeID==ticket, link.probe != nil else { return }
                    if case .success = opened {
                        link.probe?.cancel()
                        link.probe = nil
                        self.didOpen(link, since:began, reused:reused)
                    } else { self.probeFailed(link, since:began, retry:retry) }
                }
            } catch { self.probeFailed(link, since:began, retry:retry) }
        }
    }

    private func probeFailed(_ link: Link, since start: TimeInterval, retry: Bool) {
        link.probe?.cancel()
        link.probe = nil
        guard links[link.lane] === link, link.lastOK <= start, link.lastDelivery <= start else { return }
        penalty("通道探测超时")
        link.consecutiveMisses+=1
        // An idle HTTP/2 stream can keep users > 0 indefinitely. Require
        // two missed probes or a path change, and no new bytes in this probe.
        if link.users>0 && !link.pathChanged && link.consecutiveMisses<2 {
            if retry && link.ready { probe(link,retry:false) }
            return
        }
        guard link.users==0 || (link.ready && now-link.lastDelivery>4) else { return }
        let again = link.ready && link.lane == .web && backgroundSince == nil
        retire(link, recover:link.ready)
        if again { probe(connection(.web), retry:false) }
    }

    private func forward(_ parent: Channel,
                         setup: @escaping @Sendable (Channel) -> EventLoopFuture<Void>) throws -> EventLoopFuture<Channel> {
        let handler = try parent.pipeline.syncOperations.handler(type:NIOSSHHandler.self)
        let origin = try SocketAddress(ipAddress:"127.0.0.1", port:0)
        let dest = SSHChannelType.DirectTCPIP(targetHost:"127.0.0.1", targetPort:18766, originatorAddress:origin)
        let promise = loop.makePromise(of:Channel.self)
        handler.createChannel(promise, channelType:.directTCPIP(dest)) { child, _ in setup(child) }
        return promise.futureResult
    }

    fileprivate func startRequest(_ front: ConnectReader) {
        guard !stopped, !sleeping, let local = front.local, local.isActive else { front.local?.close(promise:nil); return }
        if front.media {
            queue.append(front)
            drain()
        } else {
            attach(front, lane:.web, retry:true)
        }
    }

    private func drain() {
        guard !stopped, !sleeping else { return }
        let width = counters.imageLimit
        while !queue.isEmpty && startingMedia < width {
            let reader = queue.removeFirst()
            guard reader.local?.isActive == true else { continue }
            let lane = ResearchLane.select(media:true, width:width, primary:links[.media]?.users ?? 0,
                                           secondary:links[.extra]?.users ?? 0)
            startingMedia += 1
            reader.reserved = true
            attach(reader, lane:lane, retry:true)
        }
        update()
    }

    fileprivate func release(_ front: ConnectReader) {
        queue.removeAll { $0 === front }
        front.detach?()
        front.detach = nil
        finishOpening(front)
    }

    fileprivate func finishOpening(_ front: ConnectReader) {
        if front.reserved {
            front.reserved = false
            startingMedia -= 1
            loop.execute { self.drain() }
        }
        update()
    }

    fileprivate func received(_ count: Int) {
        let stamp = now
        stats.withLock { $0.receive(count, now:stamp) }
    }

    fileprivate func response(_ status: String, target: String) {
        stats.withLock { $0.record(status, target:target) }
        if status.hasPrefix("HTTP/1.1 502 ") { penalty("网站未接通，已降低并发") }
    }

    fileprivate func timedOut(_ front: ConnectReader) {
        guard let local = front.local, local.isActive else { return }
        if front.opening { penalty("单个请求超时，其他通道继续") }
        local.close(promise:nil)
    }

    private func attach(_ front: ConnectReader, lane: ResearchLane, retry: Bool) {
        guard let local = front.local, local.isActive, !stopped, !sleeping else { return }
        let link = connection(lane)
        let reused = link.ready
        let start = now
        link.users += 1
        link.idle?.cancel()
        link.idle = nil
        front.attempt += 1
        let ticket = front.attempt
        front.detach = { [weak self,weak link,weak front] in
            guard let self, let link else { return }
            link.users -= 1
            if front?.remote != nil { link.active -= 1 }
            if link.users == 0 && (!link.ready || front?.stale == true) {
                self.retire(link, recover:link.ready)
            } else { self.scheduleIdle(link) }
        }
        // Retry once only before sending CONNECT, and only for a previously
        // authenticated transport. Never replay a request body or a rejected key.
        let failed: () -> Void = { [weak self, weak front] in
            guard let self, let front, front.attempt == ticket, local.isActive, front.remote == nil,
                  !self.stopped, !self.sleeping else { return }
            front.deadline?.cancel()
            front.deadline = nil
            if reused && retry {
                self.penalty("重建未接通的通道")
                front.stale = link.lastOK <= start
                front.detach?()
                front.detach = nil
                front.stale = false
                let replacement: ResearchLane = self.links[lane] === link ? (lane == .extra ? .media : .extra) : lane
                self.attach(front, lane:replacement, retry:false)
            } else {
                if self.counters.failure.isEmpty { self.failure("SSH 配对失败，或服务器未允许访问检索节点") }
                front.stale = link.lastOK <= start
                self.timedOut(front)
            }
        }
        front.deadline = loop.scheduleTask(in:.seconds(reused ? 5 : 11)) { failed() }
        link.future.whenComplete { [weak front] result in
            guard let front, front.attempt == ticket, local.isActive, !self.stopped,
                  self.links[lane] === link else { failed(); return }
            do {
                let parent = try result.get()
                let target = front.target
                let opened = try self.forward(parent) { remote in
                    remote.pipeline.addHandler(TunnelBytes()).flatMap {
                        remote.pipeline.addHandler(NodeReply(local:local, owner:self, target:target, front:front))
                    }
                }
                opened.whenComplete { [weak front] result in
                    switch result {
                    case .failure: failed()
                    case .success(let remote):
                        guard let front, front.attempt == ticket, local.isActive, !self.stopped,
                              self.links[lane] === link else { remote.close(promise:nil); return }
                        front.deadline?.cancel()
                        front.deadline = nil
                        front.onDelivery = { [weak self, weak link] in
                            guard let self,let link else { return }
                            link.lastDelivery=self.now
                            link.consecutiveMisses=0
                            link.pathChanged=false
                        }
                        front.remote = remote
                        link.active += 1
                        if front.media { self.stats.withLock { $0.mediaOpens += 1 } }
                        self.didOpen(link, since:start, reused:reused)
                        // Reconstruct only the origin authority. Proxy credentials stay on-device.
                        let head = "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n"
                        remote.writeAndFlush(remote.allocator.buffer(string:head)).whenFailure { _ in local.close(promise:nil) }
                        local.setOption(ChannelOptions.autoRead,value:true).whenFailure { _ in local.close(promise:nil) }
                    }
                }
            } catch { failed() }
        }
    }
}

private final class NodeErrors: ChannelInboundHandler {
    typealias InboundIn = Any
    let owner: ResearchTunnel
    init(_ owner: ResearchTunnel) { self.owner = owner }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        owner.failure((error as? StudioError)?.localizedDescription ?? "SSH 握手失败，请核对指纹和配对公钥")
        context.close(promise: nil)
    }
}

private final class ConnectReader: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    let owner: ResearchTunnel
    let credential: String
    private var bytes = Data()
    var opening = false
    var onDelivery:(() -> Void)?
    private var timeout: Scheduled<Void>?
    var remote: Channel?
    weak var local: Channel?
    var media: Bool
    var target = ""
    var reserved = false
    var detach: (() -> Void)?
    var deadline: Scheduled<Void>?
    var attempt = 0
    var stale = false
    init(_ owner: ResearchTunnel, credential: String, media: Bool) {
        self.media = media
        self.owner = owner
        self.credential = credential
    }
    func channelActive(context: ChannelHandlerContext) {
        local = context.channel
        timeout = context.eventLoop.scheduleTask(in:.seconds(26)) { [weak self] in
            guard let self else { return }
            self.owner.timedOut(self)
        }
        context.fireChannelActive()
    }
    func acknowledged() {
        timeout?.cancel()
        timeout = nil
        owner.finishOpening(self)
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        let local = context.channel
        if let remote {
            remote.writeAndFlush(buffer).whenFailure { _ in local.close(promise: nil) }
            return
        }
        guard !opening, bytes.count + buffer.readableBytes <= 8192 else {
            local.close(promise: nil)
            return
        }
        bytes.append(contentsOf: buffer.readableBytesView)
        guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else { return }
        let fields = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")
        let request = fields[0].split(separator: " ")
        guard end.upperBound == bytes.endIndex, request.count == 3, request[0] == "CONNECT",
              request[1].hasSuffix(":443"), request[1].utf8.count <= 257,
              !request[1].contains(where: { $0.isWhitespace || $0.isNewline }) else {
            local.close(promise: nil)
            return
        }
        let authorized = fields.contains { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            return parts.count == 2 && parts[0].lowercased() == "proxy-authorization"
                && parts[1].trimmingCharacters(in: .whitespaces) == "Basic " + credential
        }
        bytes.removeAll()
        guard authorized else {
            let reply = "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"Research\"\r\nContent-Length: 0\r\n\r\n"
            local.writeAndFlush(local.allocator.buffer(string: reply), promise: nil)
            return
        }
        opening = true
        target = String(request[1])
        media = media || ResearchLane.isImageHost(target)
        local.setOption(ChannelOptions.autoRead, value:false).whenComplete { result in
            if case .success = result { self.owner.startRequest(self) }
            else { local.close(promise:nil) }
        }
    }
    func channelWritabilityChanged(context: ChannelHandlerContext) {
        remote?.setOption(ChannelOptions.autoRead, value: context.channel.isWritable).whenFailure { _ in
            self.remote?.close(promise: nil)
        }
    }
    func channelInactive(context: ChannelHandlerContext) {
        timeout?.cancel()
        timeout = nil
        attempt += 1
        deadline?.cancel()
        deadline = nil
        owner.release(self)
        remote?.close(promise: nil)
        remote = nil
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}

private final class NodeReply: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    let local: Channel
    let owner: ResearchTunnel
    let target: String
    private var header = Data()
    private var ready = false
    weak var front: ConnectReader?
    init(local: Channel, owner: ResearchTunnel, target: String, front: ConnectReader) {
        self.front = front
        self.local = local
        self.owner = owner
        self.target = target
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        guard front?.remote === context.channel else { return }
        if buffer.readableBytes>0 { front?.onDelivery?() }
        if ready { owner.received(buffer.readableBytes) }
        if !ready {
            header.append(contentsOf: buffer.readableBytesView.prefix(1024))
            if let end = header.range(of: Data("\r\n\r\n".utf8)) {
                owner.response(String(decoding: header[..<end.upperBound], as: UTF8.self), target: target)
                header.removeAll()
                ready = true
                front?.acknowledged()
            } else if header.count >= 1024 {
                local.close(promise: nil)
                return
            }
        }
        local.writeAndFlush(buffer).whenFailure { _ in self.local.close(promise: nil) }
    }
    func channelWritabilityChanged(context: ChannelHandlerContext) {
        guard front?.remote === context.channel else { return }
        local.setOption(ChannelOptions.autoRead, value: context.channel.isWritable).whenFailure { _ in
            self.local.close(promise: nil)
        }
    }
    func channelInactive(context: ChannelHandlerContext) {
        if front?.remote === context.channel { local.close(promise:nil) }
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}
