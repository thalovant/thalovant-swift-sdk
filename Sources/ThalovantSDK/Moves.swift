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

/// Looks for a sleep and for another network, for one `HubSession.run()`.
///
/// A move leaves a link behind when it is seen after that link's dial began,
/// whichever call dialled: so every dial says that it begins.
final class Moves: @unchecked Sendable {
    /// How often to look, in seconds.
    static let lookSeconds: TimeInterval = 2
    /// Two looks this far apart by the clock on the wall had a sleep between.
    static let sleptSeconds: TimeInterval = 20

    private let every: TimeInterval
    private let clock: @Sendable () -> TimeInterval
    private let address: @Sendable () -> OwnAddresses
    private let lock = NSLock()
    private var here: OwnAddresses
    private var lookedAt: TimeInterval
    private var seen = 0
    private var dialledAfter = 0
    private var gate = AsyncGate()

    init(
        every: TimeInterval = Moves.lookSeconds,
        clock: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
        look: @escaping @Sendable () -> OwnAddresses = { OwnAddresses.now() }
    ) {
        self.every = every
        self.clock = clock
        address = look
        here = look()
        lookedAt = clock()
    }

    /// Whether the computer has moved since the last dial began.
    var leftBehind: Bool { lock.locked { seen != dialledAfter } }
    /// Opens at the next move.
    var next: AsyncGate { lock.locked { gate } }

    /// Looks now. After a sleep every timer is due at once, so this is also for
    /// the end of any wait. Timed by the clock on the wall: the other one may
    /// stop during a sleep.
    func look() { look(dialling: false) }
    /// A dial begins: only a move from here on leaves its link behind.
    func dialling() { look(dialling: true) }

    private func look(dialling: Bool) {
        let moved = lock.locked { () -> AsyncGate? in
            let (place, now) = (address(), clock())
            defer {
                (here, lookedAt) = (place, now)
                if dialling { dialledAfter = seen }
            }
            guard place != here || now - lookedAt > Self.sleptSeconds else { return nil }
            seen += 1
            defer { gate = AsyncGate() }
            return gate
        }
        moved?.open()
    }

    /// Looks at every interval, until cancelled: during a dial too. A dial is
    /// not timed as a whole, or a long one would pass for a sleep.
    func keepLooking() async {
        while (try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))) != nil { look() }
    }
}

/// The looks under way on one session. It has a lock of its own, and calls
/// nothing that dials: a transport tells it of a dial while holding its own.
final class MovesUnderWay: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Moves] = []
    func add(_ moves: Moves) { lock.locked { all.append(moves) } }
    func remove(_ moves: Moves) { lock.locked { all.removeAll { $0 === moves } } }
    func dialling() { for moves in lock.locked({ all }) { moves.dialling() } }
}
