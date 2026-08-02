import Foundation

/// Password hashing for SYSUAF, dependency-free.
///
/// The Python DCLix uses `bcrypt` (with a legacy bare-SHA-256 path kept
/// for migration). bcrypt isn't in the Swift standard library and pulling
/// a package in would break the "builds offline, no dependencies" rule
/// a headless cluster daemon follows -- so this implements
/// PBKDF2-HMAC-SHA-256 in pure Swift instead. Same properties that matter
/// here: per-password random salt, tunable work factor, constant-time
/// verification.
///
/// The legacy 64-hex-character SHA-256 form the Python shell wrote is
/// still *verified*, so a `syduaf.dat` produced by DCLix can be carried
/// over; those hashes are upgraded in place on the next successful login.
public enum PasswordHash {

    /// Work factor. OWASP guidance for PBKDF2-SHA-256 is 210_000 against
    /// an optimised implementation; this one is pure Swift and runs inside
    /// a simulator whose threat model is "don't store passwords in the
    /// clear", so the default is tuned to stay imperceptible in a debug
    /// build. Raise it (or lower it, in tests) through `iterations`.
    ///
    /// The count is recorded in every hash, so changing it never
    /// invalidates existing SYSUAF records.
    public nonisolated(unsafe) static var defaultIterations = 60_000

    /// `$pbkdf2-sha256$60000$<salt>$<derived>` (both base64).
    public static func make(_ password: String, iterations: Int = defaultIterations) -> String {
        var salt = [UInt8](repeating: 0, count: 16)
        for index in salt.indices { salt[index] = UInt8.random(in: 0...255) }
        let derived = pbkdf2(password: Array(password.utf8), salt: salt,
                             iterations: iterations, length: 32)
        return "$pbkdf2-sha256$\(iterations)$\(Data(salt).base64EncodedString())$\(Data(derived).base64EncodedString())"
    }

    /// Verify against either the PBKDF2 form or the legacy hex SHA-256.
    public static func verify(_ password: String, against stored: String) -> Bool {
        guard !stored.isEmpty else { return false }

        if stored.hasPrefix("$pbkdf2-sha256$") {
            let parts = stored.split(separator: "$", omittingEmptySubsequences: true).map(String.init)
            guard parts.count == 4,
                  let iterations = Int(parts[1]),
                  let salt = Data(base64Encoded: parts[2]),
                  let expected = Data(base64Encoded: parts[3]) else { return false }
            let derived = pbkdf2(password: Array(password.utf8), salt: Array(salt),
                                 iterations: iterations, length: expected.count)
            return constantTimeEquals(derived, Array(expected))
        }

        // Legacy DCLix hash: 64 lower-case hex characters of plain SHA-256.
        if stored.count == 64, stored.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) {
            let digest = SHA256.hash(Array(password.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            return constantTimeEquals(Array(hex.utf8), Array(stored.utf8))
        }

        // bcrypt hashes written by the Python shell can't be verified
        // here; the account has to have its password reset via AUTHORIZE.
        return false
    }

    /// True when `stored` uses an older scheme and should be re-hashed
    /// after a successful login.
    public static func needsUpgrade(_ stored: String) -> Bool {
        !stored.hasPrefix("$pbkdf2-sha256$")
    }

    /// Compare without leaking length-prefix timing.
    public static func constantTimeEquals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }

    // MARK: -- PBKDF2

    static func pbkdf2(password: [UInt8], salt: [UInt8], iterations: Int, length: Int) -> [UInt8] {
        var output: [UInt8] = []
        var block: UInt32 = 1
        while output.count < length {
            var blockSalt = salt
            blockSalt.append(UInt8((block >> 24) & 0xFF))
            blockSalt.append(UInt8((block >> 16) & 0xFF))
            blockSalt.append(UInt8((block >> 8) & 0xFF))
            blockSalt.append(UInt8(block & 0xFF))

            var u = HMACSHA256.authenticate(message: blockSalt, key: password)
            var accumulator = u
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = HMACSHA256.authenticate(message: u, key: password)
                    for index in accumulator.indices { accumulator[index] ^= u[index] }
                }
            }
            output.append(contentsOf: accumulator)
            block += 1
        }
        return Array(output.prefix(length))
    }
}

/// HMAC-SHA-256 (RFC 2104).
public enum HMACSHA256 {
    static let blockSize = 64

    public static func authenticate(message: [UInt8], key: [UInt8]) -> [UInt8] {
        var paddedKey = key.count > blockSize ? SHA256.hash(key) : key
        if paddedKey.count < blockSize {
            paddedKey.append(contentsOf: [UInt8](repeating: 0, count: blockSize - paddedKey.count))
        }
        let outer = paddedKey.map { $0 ^ 0x5C }
        let inner = paddedKey.map { $0 ^ 0x36 }
        let innerDigest = SHA256.hash(inner + message)
        return SHA256.hash(outer + innerDigest)
    }
}

/// SHA-256 (FIPS 180-4). Small enough to carry rather than depend on
/// CryptoKit, which keeps the package building on Linux and Windows.
public enum SHA256 {

    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    public static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                           0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]

        // Pad: 0x80, zeros, then the 64-bit big-endian bit length.
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: data.count, by: 64) {
            for index in 0..<16 {
                let offset = chunkStart + index * 4
                w[index] = (UInt32(data[offset]) << 24)
                         | (UInt32(data[offset + 1]) << 16)
                         | (UInt32(data[offset + 2]) << 8)
                         | UInt32(data[offset + 3])
            }
            for index in 16..<64 {
                let s0 = rotr(w[index - 15], 7) ^ rotr(w[index - 15], 18) ^ (w[index - 15] >> 3)
                let s1 = rotr(w[index - 2], 17) ^ rotr(w[index - 2], 19) ^ (w[index - 2] >> 10)
                w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
            }

            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for index in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let temp1 = hh &+ s1 &+ ch &+ k[index] &+ w[index]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj
                hh = g; g = f; f = e
                e = d &+ temp1
                d = c; c = b; b = a
                a = temp1 &+ temp2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        var digest: [UInt8] = []
        digest.reserveCapacity(32)
        for word in h {
            digest.append(UInt8((word >> 24) & 0xFF))
            digest.append(UInt8((word >> 16) & 0xFF))
            digest.append(UInt8((word >> 8) & 0xFF))
            digest.append(UInt8(word & 0xFF))
        }
        return digest
    }

    /// Hex digest of a string -- used for the rights-database identifier
    /// values, which the Python builds from `hash()` (non-deterministic
    /// across runs in Python 3; deterministic here, which is better).
    public static func hexDigest(_ text: String) -> String {
        hash(Array(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func rotr(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }
}
