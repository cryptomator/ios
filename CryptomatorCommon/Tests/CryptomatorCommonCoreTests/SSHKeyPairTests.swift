//
//  SSHKeyPairTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptoKit
import XCTest
@testable import CryptomatorCommonCore

class SSHKeyPairTests: XCTestCase {
	/// The files that `ssh-keygen -t ed25519 -C Cryptomator` of OpenSSH wrote for this key, which is used nowhere else.
	func testEncodingEqualsTheFilesOfOpenSSH() throws {
		let seed = try XCTUnwrap(Data(base64Encoded: "hXO4/Pb2xK8/SlDJwoxQ5kUkrfEOsTqh1RIYA9StSPo="))
		let keyPair = try SSHKeyPair(privateKey: Curve25519.Signing.PrivateKey(rawRepresentation: seed), checkNumber: 0x799E_FBDA)

		XCTAssertEqual([
			"-----BEGIN OPENSSH PRIVATE KEY-----",
			"b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW",
			"QyNTUxOQAAACDG1djk8i0lG35fZQHfo2hRbn5WBtnyAqHWynLYxAVQIAAAAJB5nvvaeZ77",
			"2gAAAAtzc2gtZWQyNTUxOQAAACDG1djk8i0lG35fZQHfo2hRbn5WBtnyAqHWynLYxAVQIA",
			"AAAECFc7j89vbErz9KUMnCjFDmRSSt8Q6xOqHVEhgD1K1I+sbV2OTyLSUbfl9lAd+jaFFu",
			"flYG2fICodbKctjEBVAgAAAAC0NyeXB0b21hdG9yAQI=",
			"-----END OPENSSH PRIVATE KEY-----",
			""
		], keyPair.privateKey.components(separatedBy: "\n"))
		XCTAssertEqual("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMbV2OTyLSUbfl9lAd+jaFFuflYG2fICodbKctjEBVAg Cryptomator", keyPair.publicKey)
	}

	func testEveryKeyIsNew() {
		XCTAssertNotEqual(SSHKeyPair().publicKey, SSHKeyPair().publicKey)
	}
}
