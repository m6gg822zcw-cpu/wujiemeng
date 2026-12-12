import Foundation
import CryptoKit
import os
import NIOCore
import NIOPosix
import NIOSSH
import NIOHTTP1

enum InferenceSSH {
    static let keySlot = "private-inference.ed25519"
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    static func publicKey(create: Bool) throws -> String {
        let key = try deviceKey(create: create)
        return String(openSSHPublicKey: key.publicKey)
    }

    private static func deviceKey(create: Bool) throws -> NIOSSHPrivateKey {
        let stored = Keychain.read(keySlot)
        if !stored.isEmpty {
            guard let bytes = Data(base64Encoded: stored) else { throw StudioError("设备密钥无效") }
            return NIOSSHPrivateKey(ed25519Key: try Curve25519.Signing.PrivateKey(rawRepresentation: bytes))
        }
        guard create else { throw StudioError("请先生成设备公钥并在服务器上配对") }
        let key = Curve25519.Signing.PrivateKey()
        try Keychain.write(keySlot, value: key.rawRepresentation.base64EncodedString())
        return NIOSSHPrivateKey(ed25519Key: key)
    }

    static func request(_ c: InferenceConnection, _ req: URLRequest, limit: Int = 256 * 1024) async throws -> (Int, Data) {
        guard !c.host.isEmpty, !c.user.isEmpty, (1...65535).contains(c.port), c.fingerprint.hasPrefix("SHA256:") else {
            throw StudioError("请填写 SSH 主机、用户、端口及服务器的 SHA256 指纹")
        }
        let identity = try deviceKey(create: false)
        let loop = group.next()
        let reply = TunnelReply(loop)
        let started = ProcessInfo.processInfo.systemUptime
        return try await withTaskCancellationHandler(operation: {
            loop.execute {
                guard !reply.finished else { return }
                reply.timeout = loop.scheduleTask(in: .seconds(90)) { reply.fail(StudioError("SSH 连接或反推超时")) }
                ClientBootstrap(group: loop).connectTimeout(.seconds(12)).channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let auth = TunnelAuth(c, identity)
                        let ssh = NIOSSHHandler(role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: auth)),
                                                allocator: channel.allocator, inboundChildChannelInitializer: nil)
                        try channel.pipeline.syncOperations.addHandler(ssh)
                        try channel.pipeline.syncOperations.addHandler(TunnelErrors(reply))
                    }
                }.connect(host: c.host, port: c.port).whenComplete { result in
                    switch result {
                    case .failure(let error): reply.fail(error)
                    case .success(let parent):
                        if reply.finished { parent.close(promise: nil); return }
                        reply.parent = parent
                        parent.closeFuture.whenComplete { _ in reply.fail(StudioError("SSH 连接已关闭，请检查配对公钥与服务器配置")) }
                        do {
                            let ssh = try parent.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                            let open = loop.makePromise(of: Channel.self)
                            let address = try SocketAddress(ipAddress:"127.0.0.1",port:0)
                            let target = SSHChannelType.DirectTCPIP(targetHost:"127.0.0.1",targetPort:8765,originatorAddress:address)
                            ssh.createChannel(open, channelType:.directTCPIP(target)) { child, _ in
                                child.pipeline.addHandler(TunnelBytes()).flatMap {
                                    child.pipeline.addHTTPClientHandlers()
                                }.flatMap { child.pipeline.addHandler(TunnelHTTP(reply,limit:limit)) }
                            }
                            open.futureResult.whenComplete { opened in
                                switch opened {
                                case .failure(let error): reply.fail(error)
                                case .success(let child):
                                    guard !reply.finished else { child.close(promise:nil); return }
                                    reply.connected = ProcessInfo.processInfo.systemUptime
                                    if limit == 65536 {
                                        let ms = Int((reply.connected-started)*1000)
                                        Logger().info("学习 SSH 建连耗时 \(ms) ms")
                                    }
                                    child.closeFuture.whenComplete { _ in reply.fail(StudioError("反推服务提前关闭连接")) }
                                    var headers = HTTPHeaders()
                                    for (k,v) in req.allHTTPHeaderFields ?? [:] { headers.add(name:k,value:v) }
                                    let data = req.httpBody
                                    headers.add(name:"Host",value:"127.0.0.1:8765")
                                    headers.add(name:"Connection",value:"close")
                                    headers.add(name:"Content-Length",value:String(data?.count ?? 0))
                                    let u = req.url!
                                    let path = u.path + (u.query.map { "?" + $0 } ?? "")
                                    let head = HTTPRequestHead(version:.http1_1,method:data == nil ? .GET : .POST,uri:path,headers:headers)
                                    child.write(HTTPClientRequestPart.head(head),promise:nil)
                                    if let data { child.write(HTTPClientRequestPart.body(.byteBuffer(child.allocator.buffer(bytes:data))),promise:nil) }
                                    child.writeAndFlush(HTTPClientRequestPart.end(nil)).whenFailure { reply.fail($0) }
                                }
                            }
                        } catch { reply.fail(error) }
                    }
                }
            }
            return try await reply.promise.futureResult.get()
        }, onCancel: { loop.execute { reply.fail(CancellationError()) } })
    }
}

private final class TunnelAuth: NIOSSHClientUserAuthenticationDelegate, NIOSSHClientServerAuthenticationDelegate {
    let config: InferenceConnection
    var key: NIOSSHPrivateKey?
    init(_ config: InferenceConnection, _ key: NIOSSHPrivateKey) { self.config = config; self.key = key }
    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard availableMethods.contains(.publicKey), let key else {
            nextChallengePromise.succeed(nil); return
        }
        self.key = nil
        nextChallengePromise.succeed(.init(username:config.user,serviceName:"ssh-connection",offer:.privateKey(.init(privateKey:key))))
    }
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise promise: EventLoopPromise<Void>) {
        let fields = String(openSSHPublicKey:hostKey).split(separator:" ")
        guard fields.count >= 2, let bytes = Data(base64Encoded:String(fields[1])) else {
            promise.fail(StudioError("服务器公钥格式无效")); return
        }
        let digest = Data(SHA256.hash(data:bytes)).base64EncodedString().replacingOccurrences(of:"=",with:"")
        guard "SHA256:" + digest == config.fingerprint else {
            promise.fail(StudioError("服务器指纹不匹配，连接已停止")); return
        }
        promise.succeed(Void())
    }
}

private final class TunnelReply: @unchecked Sendable {
    let promise: EventLoopPromise<(Int,Data)>
    var parent: Channel?
    var timeout: Scheduled<Void>?
    var finished = false
    var connected: TimeInterval = 0
    init(_ loop: EventLoop) { promise = loop.makePromise() }
    func finish(_ result: Result<(Int,Data), Error>) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        timeout = nil
        promise.completeWith(result)
        parent?.close(promise:nil)
        parent = nil
    }
    func fail(_ error: Error) { finish(.failure(error)) }
}

private final class TunnelErrors: ChannelInboundHandler {
    typealias InboundIn = Any
    let reply: TunnelReply
    init(_ reply: TunnelReply) { self.reply = reply }
    func errorCaught(context: ChannelHandlerContext, error: Error) { reply.fail(error); context.close(promise:nil) }
}

private final class TunnelBytes: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .channel = message.type, case .byteBuffer(let buffer) = message.data else {
            context.fireErrorCaught(StudioError("SSH 返回了未知数据")); return
        }
        context.fireChannelRead(wrapInboundOut(buffer))
    }
    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(.init(type:.channel,data:.byteBuffer(unwrapOutboundIn(data)))),promise:promise)
    }
}

private final class TunnelHTTP: ChannelInboundHandler {
    typealias InboundIn = HTTPClientResponsePart
    let reply: TunnelReply
    var status = 0
    var bytes = Data()
    let limit: Int
    init(_ reply: TunnelReply, limit:Int) { self.reply = reply; self.limit = limit }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head): status = Int(head.status.code)
        case .body(let buf):
            guard bytes.count + buf.readableBytes <= limit else { reply.fail(StudioError("服务返回数据过大")); return }
            bytes.append(contentsOf:buf.readableBytesView)
        case .end:
            if limit == 65536 {
                let ms = Int((ProcessInfo.processInfo.systemUptime - reply.connected)*1000)
                Logger().info("学习 SSH 请求往返耗时 \(ms) ms")
            }
            reply.finish(.success((status,bytes)))
        }
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) { reply.fail(error) }
}
