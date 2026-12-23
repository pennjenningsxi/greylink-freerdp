// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import NIOCore

/// Byte-stream access to a remote command (stdin/stdout), used by the SCP protocol
/// and for running small helper commands such as directory listings.
/// Designed for a single reader at a time.
final class SSHExecChannel: @unchecked Sendable {
    var channel: Channel?

    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var head = 0
    private var closed = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var stderrBytes: [UInt8] = []
    private(set) var exitStatus: Int?

    var stderrText: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: stderrBytes, as: UTF8.self)
    }

    // MARK: Producer side (called from the event loop)

    func append(_ bytes: [UInt8]) {
        lock.lock()
        buffer.append(contentsOf: bytes)
        let w = waiter; waiter = nil
        lock.unlock()
        w?.resume()
    }

    func appendStdErr(_ bytes: [UInt8]) {
        lock.lock(); stderrBytes.append(contentsOf: bytes); lock.unlock()
    }

    func markClosed(exitStatus: Int?) {
        lock.lock()
        closed = true
        self.exitStatus = exitStatus
        let w = waiter; waiter = nil
        lock.unlock()
        w?.resume()
    }

    // MARK: Consumer side

    private var available: Int { buffer.count - head }

    private func waitForData() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if available > 0 || closed {
                lock.unlock()
                cont.resume()
            } else {
                waiter = cont
                lock.unlock()
            }
        }
    }

    /// Returns up to `max` bytes, waiting until at least one is available.
    /// Returns an empty array at end of stream.
    func read(upTo max: Int) async -> [UInt8] {
        while true {
            lock.lock()
            if available > 0 {
                let n = min(max, available)
                let out = Array(buffer[head..<(head + n)])
                head += n
                if head > 65_536 && head * 2 > buffer.count {
                    buffer.removeFirst(head); head = 0
                }
                lock.unlock()
                return out
            }
            if closed { lock.unlock(); return [] }
            lock.unlock()
            await waitForData()
        }
    }

    func readByte() async throws -> UInt8 {
        let b = await read(upTo: 1)
        guard let first = b.first else { throw SSHError.connectionClosed }
        return first
    }

    func readLine() async throws -> String {
        var line: [UInt8] = []
        while true {
            let b = try await readByte()
            if b == 0x0A { break }
            line.append(b)
        }
        return String(decoding: line, as: UTF8.self)
    }

    func readToEnd() async throws -> [UInt8] {
        var all: [UInt8] = []
        while true {
            let chunk = await read(upTo: 65_536)
            if chunk.isEmpty { return all }
            all.append(contentsOf: chunk)
        }
    }

    func write(_ bytes: [UInt8]) async throws {
        guard let channel, channel.isActive else { throw SSHError.connectionClosed }
        try await channel.writeAndFlush(channel.allocator.buffer(bytes: bytes)).get()
    }

    /// Half-closes our side (sends SSH EOF) so the remote command sees end of input.
    func sendEOF() async throws {
        guard let channel, channel.isActive else { return }
        try? await channel.close(mode: .output).get()
    }

    func waitForExit() async -> Int? {
        _ = try? await readToEnd()
        return exitStatus
    }

    func close() {
        channel?.close(promise: nil)
    }
}
