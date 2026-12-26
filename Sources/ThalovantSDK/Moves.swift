import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Tells when this computer or phone has moved: it slept, or its network
// changed. A link does not survive either, but no word of that comes through:
// it looks up until the system gives its socket up, many minutes later.

/// The addresses this computer goes out from.
struct OwnAddresses: Equatable, Sendable {
    var ipv4: String?
    var ipv6: String?

    /// Another address means another network. Nothing is sent: a UDP socket
    /// only looks up its way out, towards addresses kept for documentation. No
    /// way out, or no socket, is no address.
    static func now() -> OwnAddresses {
        var far4 = sockaddr_in()
        far4.sin_family = sa_family_t(AF_INET)
        far4.sin_port = in_port_t(9).bigEndian
        inet_pton(AF_INET, "192.0.2.1", &far4.sin_addr)
        var far6 = sockaddr_in6()
        far6.sin6_family = sa_family_t(AF_INET6)
        far6.sin6_port = in_port_t(9).bigEndian
        inet_pton(AF_INET6, "2001:db8::1", &far6.sin6_addr)
        #if canImport(Darwin)
        far4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        far6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        return OwnAddresses(
            ipv4: near(AF_INET, far4).flatMap { text(AF_INET, $0.sin_addr) },
            ipv6: near(AF_INET6, far6).flatMap { text(AF_INET6, $0.sin6_addr) })
    }

    /// The address of this side of a UDP socket connected to `far`.
    private static func near<Address>(_ family: Int32, _ far: Address) -> Address? {
        #if canImport(Glibc)
        let descriptor = socket(family, Int32(SOCK_DGRAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        #else
        let descriptor = socket(family, SOCK_DGRAM, 0)
        #endif
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var address = far
        var length = socklen_t(MemoryLayout<Address>.size)
        let found = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        return found ? address : nil
    }

    private static func text<Address>(_ family: Int32, _ address: Address) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let written = withUnsafeBytes(of: address) {
            inet_ntop(family, $0.baseAddress!, &buffer, socklen_t(buffer.count)) != nil
        }
        return written ? String(cString: buffer) : nil
    }
}

/// Watches for a sleep and for another network, for one `HubSession.run()`.
struct Moves: Sendable {
    /// How often to look, in seconds.
    static let lookSeconds: TimeInterval = 2
    /// A look that took this long by the clock on the wall was a sleep.
    static let sleptSeconds: TimeInterval = 20

    private let every: TimeInterval
    private let clock: @Sendable () -> TimeInterval
    private let look: @Sendable () -> OwnAddresses
    private var here: OwnAddresses
    private var sleptDialling = false

    init(
        every: TimeInterval = Moves.lookSeconds,
        clock: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
        look: @escaping @Sendable () -> OwnAddresses = { OwnAddresses.now() }
    ) {
        self.every = every
        self.clock = clock
        self.look = look
        here = look()
    }

    /// From here on, a move is one away from the network of this moment.
    mutating func settle() { here = look() }

    /// Runs `dial`; a sleep meanwhile is told by the next `during`. Timed look
    /// by look: a dial that takes long is not a sleep.
    mutating func dialling(_ dial: () async throws -> Void) async throws {
        let (clock, every, started) = (self.clock, self.every, self.clock())
        let looking = Task { () -> Bool in
            var since = started
            while true {
                let ended = (try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))) == nil
                let now = clock()
                if now - since > Self.sleptSeconds { return true }
                if ended { return false }
                since = now
            }
        }
        let outcome: Result<Void, Error>
        do { outcome = .success(try await dial()) } catch { outcome = .failure(error) }
        looking.cancel()
        sleptDialling = await looking.value
        try outcome.get()
    }

    /// Waits until `wait` says it is over, for `limit` at most, or for a move;
    /// whether the computer moved. `wait` is called again for every look, with
    /// the seconds it may take.
    ///
    /// After a sleep every timer is due at once, so whatever ends a look, its
    /// length is asked for. By the clock on the wall: the other one may stop
    /// during a sleep.
    mutating func during(
        _ limit: TimeInterval, _ wait: @Sendable (TimeInterval) async -> Bool
    ) async -> Bool {
        if sleptDialling {
            sleptDialling = false
            return true
        }
        let end = questionClock() + limit
        while true {
            let since = clock()
            let now = look()
            if now != here {
                here = now
                return true
            }
            let left = max(0, end - questionClock())
            let over = await wait(min(left, every))
            if clock() - since > Self.sleptSeconds { return true }
            if over || left <= every || Task.isCancelled { return false }
        }
    }
}
