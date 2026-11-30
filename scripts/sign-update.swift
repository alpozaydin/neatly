// Signs neatly's update downloads, so the app installs only updates its maintainer made.
//
//   swift scripts/sign-update.swift new-key <key file>                   make a key; prints its public half
//   swift scripts/sign-update.swift public <key file>                    print the public half of a key
//   swift scripts/sign-update.swift sign <key file> <version> <tarball>  print the signature (base64)
//
// The key file holds the private key (base64). Keep it off GitHub: a signature is only worth something if whoever
// can publish a release can't also make one. The app checks signatures in Updater.swift (Updater.signed).
import CryptoKit
import Foundation

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
let a = CommandLine.arguments.dropFirst().map { $0 }
guard let cmd = a.first, a.count >= 2 else { fail("usage: sign-update.swift new-key|public|sign <key file> [version tarball]") }
let keyFile = URL(fileURLWithPath: a[1])

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOf: keyFile, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("can't read the key in \(keyFile.path)") }
    return key
}

switch cmd {
case "new-key":
    guard !FileManager.default.fileExists(atPath: keyFile.path) else { fail("\(keyFile.path) exists: not overwritten") }
    let key = Curve25519.Signing.PrivateKey()
    FileManager.default.createFile(atPath: keyFile.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                   attributes: [.posixPermissions: 0o600])
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard a.count == 4, let data = try? Data(contentsOf: URL(fileURLWithPath: a[3])) else { fail("usage: sign <key file> <version> <tarball>") }
    let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    // Must match Updater.message(version:sha256:).
    let message = Data("neatly update \(a[2])\n\(hex)\n".utf8)
    print(try! loadKey().signature(for: message).base64EncodedString())
default:
    fail("unknown command \(cmd)")
}
