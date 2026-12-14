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
    var configuration: ProxyConfiguration {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
        proxy.allowFailover = false
        proxy.applyCredential(username: "research", password: password)
        return proxy
    }
}

// Listener, SSH parent, child channels and their state all use the same NIO event loop.
// Only a snapshot of counters and the immutable route are shared with the UI.
final class ResearchTunnel: @unchecked Sendable {
    struct Counters {
        var accepted = 0
        var denied = 0
        var failure = ""
        var connected = false
        var forwarded = false
        // Only the two built-in test hosts need per-destination confirmation.
        var verified = [String: Int]()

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
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let loop = ResearchTunnel.group.next()
    private let config: InferenceConnection
    private let identity: NIOSSHPrivateKey
    private let password = UUID().uuidString
    private let stats = OSAllocatedUnfairLock(initialState: Counters())
    private var listener: Channel?
    private var parent: EventLoopFuture<Channel>?
    private var clients = [ObjectIdentifier: Channel]()
    private var stopped = false
    var counters: Counters { stats.withLock { $0 } }

    init(_ address: ResearchAddress) throws {
        config = try address.checked().ssh
        identity = try InferenceSSH.deviceKey(create: false)
    }

    func start() async throws -> ResearchRoute {
        let credential = Data(("research:" + password).utf8).base64EncodedString()
        let channel = try await ServerBootstrap(group: Self.group)
            .childChannelInitializer { [weak self] local in
                guard let self, !self.stopped, self.clients.count < 40 else { return local.close() }
                self.clients[ObjectIdentifier(local)] = local
                local.closeFuture.whenComplete { [weak self] _ in
                    self?.clients[ObjectIdentifier(local)] = nil
                }
                return local.pipeline.addHandler(ConnectReader(self, credential: credential))
            }.bind(host: "127.0.0.1", port: 0).get()
        return try await loop.submit {
            guard !self.stopped, let port = channel.localAddress?.port, port > 0 else {
                channel.close(promise: nil)
                throw StudioError("无法启动手机上的节点连接")
            }
            self.listener = channel
            return ResearchRoute(port: UInt16(port), password: self.password)
        }.get()
    }

    func stop() {
        loop.execute {
            self.stopped = true
            self.listener?.close(promise: nil)
            self.listener = nil
            self.disconnect()
        }
    }

    func suspend() {
        loop.execute { self.disconnect() }
    }
    private func disconnect() {
        stats.withLock { $0.connected = false; $0.forwarded = false }
        for channel in Array(clients.values) { channel.close(promise: nil) }
        clients.removeAll()
        parent?.whenSuccess { $0.close(promise: nil) }
        parent = nil
    }

    private func connection() -> EventLoopFuture<Channel> {
        if let parent { return parent }
        stats.withLock {
            $0.connected = false
            $0.forwarded = false
            $0.failure = ""
        }
        let future = ClientBootstrap(group: loop).connectTimeout(.seconds(10))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let auth = TunnelAuth(self.config, self.identity)
                    let ssh = NIOSSHHandler(role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: auth)),
                                            allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(NodeErrors(self))
                }
            }.connect(host: config.host, port: config.port)
        parent = future
        future.whenFailure { [weak self] _ in
            if self?.parent === future { self?.parent = nil }
        }
        future.whenSuccess { [weak self] channel in
            if self?.parent === future { self?.stats.withLock { $0.connected = true } }
            channel.closeFuture.whenComplete { [weak self] _ in
                if self?.parent === future { self?.parent = nil }
            }
        }
        return future
    }

    fileprivate func failure(_ message: String) {
        stats.withLock { $0.failure = message }
    }
    fileprivate func response(_ status: String, target: String) {
        stats.withLock { $0.record(status, target: target) }
    }
    fileprivate func open(_ local: Channel, target: String, front: ConnectReader) {
        connection().whenComplete { result in
            guard local.isActive, !self.stopped else { return }
            do {
                let parent = try result.get()
                let handler = try parent.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let promise = self.loop.makePromise(of: Channel.self)
                let origin = try SocketAddress(ipAddress: "127.0.0.1", port: 0)
                let destination = SSHChannelType.DirectTCPIP(targetHost: "127.0.0.1", targetPort: 18766,
                                                             originatorAddress: origin)
                handler.createChannel(promise, channelType: .directTCPIP(destination)) { remote, _ in
                    remote.pipeline.addHandler(TunnelBytes()).flatMap {
                        remote.pipeline.addHandler(NodeReply(local: local, owner: self, target: target))
                    }
                }
                promise.futureResult.whenComplete { opened in
                    switch opened {
                    case .failure:
                        if self.counters.failure.isEmpty { self.failure("SSH 配对失败，或服务器未允许访问检索节点") }
                        local.close(promise: nil)
                    case .success(let remote):
                        guard local.isActive, !self.stopped else { remote.close(promise: nil); return }
                        self.stats.withLock { $0.forwarded = true }
                        front.remote = remote
                        // Recreate the CONNECT line. Never forward local proxy credentials.
                        let head = "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n"
                        remote.writeAndFlush(remote.allocator.buffer(string: head)).whenFailure { _ in
                            local.close(promise: nil)
                        }
                        local.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in local.close(promise: nil) }
                    }
                }
            } catch {
                self.failure("无法连接 SSH，请检查主机、端口和主机指纹")
                local.close(promise: nil)
            }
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

private final class ConnectReader: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    let owner: ResearchTunnel
    let credential: String
    private var bytes = Data()
    private var opening = false
    private var timeout: Scheduled<Void>?
    var remote: Channel?
    init(_ owner: ResearchTunnel, credential: String) {
        self.owner = owner
        self.credential = credential
    }
    func channelActive(context: ChannelHandlerContext) {
        let local = context.channel
        timeout = local.eventLoop.scheduleTask(in: .seconds(26)) {
            if self.remote == nil {
                if self.opening { self.owner.suspend() }
                local.close(promise: nil)
            }
        }
        context.fireChannelActive()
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
        local.setOption(ChannelOptions.autoRead, value: false).whenSuccess {
            self.owner.open(local, target: String(request[1]), front: self)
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
    init(local: Channel, owner: ResearchTunnel, target: String) {
        self.local = local
        self.owner = owner
        self.target = target
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        if !ready {
            header.append(contentsOf: buffer.readableBytesView.prefix(1024))
            if let end = header.range(of: Data("\r\n\r\n".utf8)) {
                owner.response(String(decoding: header[..<end.upperBound], as: UTF8.self), target: target)
                header.removeAll()
                ready = true
            } else if header.count >= 1024 {
                local.close(promise: nil)
                return
            }
        }
        local.writeAndFlush(buffer).whenFailure { _ in self.local.close(promise: nil) }
    }
    func channelWritabilityChanged(context: ChannelHandlerContext) {
        local.setOption(ChannelOptions.autoRead, value: context.channel.isWritable).whenFailure { _ in
            self.local.close(promise: nil)
        }
    }
    func channelInactive(context: ChannelHandlerContext) {
        local.close(promise: nil)
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}
