// signs a release zip with the ed25519 update key
// usage: CLAMPERL_UPDATE_PRIVATE_KEY=<base64> swift scripts/sign-update.swift Clamperl.zip > Clamperl.zip.sig
import CryptoKit
import Foundation

guard let keyB64 = ProcessInfo.processInfo.environment["CLAMPERL_UPDATE_PRIVATE_KEY"],
      let keyData = Data(base64Encoded: keyB64),
      CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("missing CLAMPERL_UPDATE_PRIVATE_KEY or zip path\n".utf8))
    exit(1)
}

let key = try Curve25519.Signing.PrivateKey(rawRepresentation: keyData)
let zip = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let signature = try key.signature(for: zip)
guard key.publicKey.isValidSignature(signature, for: zip) else { exit(1) }
print(signature.base64EncodedString())
