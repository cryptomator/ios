//
//  SSHKeyPair.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptoKit
import Foundation

public struct SSHKeyPair: Equatable, Sendable {
	private static let keyType = "ssh-ed25519"
	private static let comment = "Cryptomator"

	/// In OpenSSH's format, without a passphrase.
	public let privateKey: String
	/// The line that belongs into the server's `authorized_keys`.
	public let publicKey: String

	public init() {
		self.init(privateKey: Curve25519.Signing.PrivateKey(), checkNumber: .random(in: .min ... .max))
	}

	/// - Parameter checkNumber: Any number. It is written twice, by which a reader of an encrypted key recognizes the right passphrase.
	init(privateKey: Curve25519.Signing.PrivateKey, checkNumber: UInt32) {
		let publicKeyData = privateKey.publicKey.rawRepresentation
		var publicSection = Data()
		publicSection.appendSSHString(Data(Self.keyType.utf8))
		publicSection.appendSSHString(publicKeyData)

		var privateSection = Data()
		privateSection.appendSSHInteger(checkNumber)
		privateSection.appendSSHInteger(checkNumber)
		privateSection.append(publicSection)
		privateSection.appendSSHString(privateKey.rawRepresentation + publicKeyData)
		privateSection.appendSSHString(Data(Self.comment.utf8))
		var padding: UInt8 = 1
		while !privateSection.count.isMultiple(of: 8) {
			privateSection.append(padding)
			padding += 1
		}

		var file = Data("openssh-key-v1\0".utf8)
		// No cipher, no key derivation and no options for it.
		file.appendSSHString(Data("none".utf8))
		file.appendSSHString(Data("none".utf8))
		file.appendSSHString(Data())
		// The number of keys.
		file.appendSSHInteger(1)
		file.appendSSHString(publicSection)
		file.appendSSHString(privateSection)
		self.privateKey = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(file.base64Lines)\n-----END OPENSSH PRIVATE KEY-----\n"
		self.publicKey = "\(Self.keyType) \(publicSection.base64EncodedString()) \(Self.comment)"
	}
}

private extension Data {
	private static let maxLineLength = 70

	var base64Lines: String {
		var remainingText = Substring(base64EncodedString())
		var lines = [Substring]()
		while !remainingText.isEmpty {
			lines.append(remainingText.prefix(Self.maxLineLength))
			remainingText = remainingText.dropFirst(Self.maxLineLength)
		}
		return lines.joined(separator: "\n")
	}

	mutating func appendSSHInteger(_ value: UInt32) {
		Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
	}

	mutating func appendSSHString(_ value: Data) {
		appendSSHInteger(UInt32(value.count))
		append(value)
	}
}
