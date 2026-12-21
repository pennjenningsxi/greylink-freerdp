import NIOCore

// GreyLink addition: SSH-level keepalive, like OpenSSH's ServerAliveInterval.
extension NIOSSHHandler {
    /// Sends OpenSSH's `keepalive@openssh.com` global request with want-reply set.
    ///
    /// Servers must answer a want-reply request, usually with "failure" since they don't know it;
    /// any answer proves the connection is alive, so `promise` succeeds for both. It fails only if
    /// the connection is gone. If the server never answers, the promise stays pending: callers count
    /// unanswered keepalives themselves.
    ///
    /// Must be called on the channel's event loop.
    public func sendKeepAlive(promise: EventLoopPromise<Void>) {
        let reply = promise.futureResult.eventLoop.makePromise(of: ByteBuffer?.self)
        reply.futureResult.whenComplete { result in
            switch result {
            case .success:
                promise.succeed(())
            case .failure(let error as NIOSSHError) where error.type == .globalRequestRefused:
                promise.succeed(())
            case .failure(let error):
                promise.fail(error)
            }
        }
        let message = SSHMessage.GlobalRequestMessage(
            wantReply: true,
            type: .unknown("keepalive@openssh.com", ByteBuffer())
        )
        self.sendGlobalRequestMessage(message, promise: reply)
    }
}
