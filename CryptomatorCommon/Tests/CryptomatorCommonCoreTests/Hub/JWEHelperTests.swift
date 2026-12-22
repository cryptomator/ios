//
//  JWEHelperTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Philipp Schmid on 25.12.23.
//  Copyright © 2023 Skymatic GmbH. All rights reserved.

import CryptoKit
import CryptomatorCommonCore
import JOSESwift
import SwiftECC
import XCTest
@testable import CryptomatorCryptoLib

final class JWEHelperTests: XCTestCase {
	// key pairs from frontend tests (crypto.spec.ts):
	private let userPrivKey = "MIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDDCi4K1Ts3DgTz/ufkLX7EGMHjGpJv+WJmFgyzLwwaDFSfLpDw0Kgf3FKK+LAsV8r+hZANiAARLOtFebIjxVYUmDV09Q1sVxz2Nm+NkR8fu6UojVSRcCW13tEZatx8XGrIY9zC7oBCEdRqDc68PMSvS5RA0Pg9cdBNc/kgMZ1iEmEv5YsqOcaNADDSs0bLlXb35pX7Kx5Y="
	private let devicePrivKey = "MIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDB2bmFCWy2p+EbAn8NWS5Om+GA7c5LHhRZb8g2pSMSf0fsd7k7dZDVrnyHFiLdd/YGhZANiAAR6bsjTEdXKWIuu1Bvj6Y8wySlIROy7YpmVZTY128ItovCD8pcR4PnFljvAIb2MshCdr1alX4g6cgDOqcTeREiObcSfucOU9Ry1pJ/GnX6KA0eSljrk6rxjSDos8aiZ6Mg="

	/// used for JWE generation in frontend: (jwe.spec.ts):
	private static let privKey = "ME8CAQAwEAYHKoZIzj0CAQYFK4EEACIEODA2AgEBBDEA6QybmBitf94veD5aCLr7nlkF5EZpaXHCfq1AXm57AKQyGOjTDAF9EQB28fMywTDQ"

	/// Shared because SwiftECC imports this key, which is slow in debug builds.
	private static let importedPrivKey = Result { try P384.KeyAgreement.PrivateKey(pkcs8DerRepresentation: XCTUnwrap(Data(base64Encoded: privKey))) }

	/// Vault key for userPrivKey in the format of Hub's web app (`Recipient.ecdhEs` in jwe.ts)
	private static let vaultKeyECDHESA256KW = """
	eyJlbmMiOiJBMjU2R0NNIiwia2lkIjoib3JnLmNyeXB0b21hdG9yLmh1Yi51c2Vya2V5IiwiYWxnIjo\
	iRUNESC1FUytBMjU2S1ciLCJlcGsiOnsia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwia3R5IjoiRUMiLC\
	J4IjoiWk92b2JHUXQxbkcwdklUY1pxWnJoN0dONk8yV295czhiMWNGUENtTllzWjJYYnUtV2ZkenNJb\
	TV3SVcyUEpIQiIsInkiOiJPQ0pLcmFQS1BzVzBrODlxNXVpR2h4TnNpSlcyRTFReV9iSlBnSTdZX29n\
	ZlRxaVV3WTNEWm9kQ2tacjJEbk9pIiwiY3J2IjoiUC0zODQifSwiYXB1IjoiIiwiYXB2IjoiIn0.1Z2\
	-smz4wLP1d2_ikpBmgRPJC8hkLX4rglVz0InnjtnsIVhYpRci3g.562SGgcDx-6gOhqR.LH6wIBKZ_V\
	ziDnE0EC1yI6F9ZfggRZjV8JWSGu64VwcsThzOWDy6oLf9OjQEw5jPBsDkGSa5Nr6yIqEj_Dw56qZFI\
	tEByTwiArUjOEbkW17h-s5kWDhX2iOOiE_jdkFrUEE.G4XkLzr_AYW4pFGjghbJCQ
	"""

	func testImportPKCS8Key() throws {
		let webKey = try XCTUnwrap(Data(base64Encoded: userPrivKey))
		let privateNumber = webKey[35 ..< 83]
		let publicKey = webKey.suffix(97)
		let encodings = try [
			80: p384PKCS8Key(privateNumber: privateNumber),
			185: webKey,
			194: P384.KeyAgreement.PrivateKey(rawRepresentation: privateNumber).derPkcs8()
		]
		for (size, encoding) in encodings {
			XCTAssertEqual(encoding.count, size)
			let privateKey = try P384.KeyAgreement.PrivateKey(pkcs8DerRepresentation: encoding)
			XCTAssertEqual(privateKey.x963Representation, publicKey + privateNumber, "\(size) bytes")
		}
	}

	func testImportPKCS8KeyWithLeadingZeroInPrivateNumber() throws {
		let encoding = try XCTUnwrap(Data(base64Encoded: Self.privKey))
		XCTAssertEqual(encoding.count, 81)
		XCTAssertEqual(try Self.importedPrivKey.get().rawRepresentation, encoding.suffix(48))
	}

	func testImportPKCS8KeyRefusesOtherKeys() throws {
		// userPrivKey as SEC1
		let sec1Key = try XCTUnwrap(Data(base64Encoded: "MIGkAgEBBDDCi4K1Ts3DgTz/ufkLX7EGMHjGpJv+WJmFgyzLwwaDFSfLpDw0Kgf3FKK+LAsV8r+gBwYFK4EEACKhZANiAARLOtFebIjxVYUmDV09Q1sVxz2Nm+NkR8fu6UojVSRcCW13tEZatx8XGrIY9zC7oBCEdRqDc68PMSvS5RA0Pg9cdBNc/kgMZ1iEmEv5YsqOcaNADDSs0bLlXb35pX7Kx5Y="))
		let brainpoolP384Key = Data([0x30, 0x52, 0x02, 0x01, 0x00, 0x30, 0x14, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x09, 0x2B, 0x24, 0x03, 0x03, 0x02, 0x08, 0x01, 0x01, 0x0B, 0x04, 0x37, 0x30, 0x35, 0x02, 0x01, 0x01, 0x04, 0x30]) + Data(repeating: 0x11, count: 48)
		let curveOrder = Data(repeating: 0xFF, count: 24) + [0xC7, 0x63, 0x4D, 0x81, 0xF4, 0x37, 0x2D, 0xDF, 0x58, 0x1A, 0x0D, 0xB2, 0x48, 0xB0, 0xA7, 0x7A, 0xEC, 0xEC, 0x19, 0x6A, 0xCC, 0xC5, 0x29, 0x73]
		let refusedKeys = [
			"SEC1": sec1Key,
			"P-256": P256.KeyAgreement.PrivateKey().derRepresentation,
			"brainpoolP384r1": brainpoolP384Key,
			"private number 0": p384PKCS8Key(privateNumber: Data(count: 48)),
			"private number equal to the curve order": p384PKCS8Key(privateNumber: curveOrder)
		]
		for (name, key) in refusedKeys {
			XCTAssertThrowsError(try P384.KeyAgreement.PrivateKey(pkcs8DerRepresentation: key), name)
		}
	}

	func testDecryptUserKeyECDHES() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrZXlfb3BzIjpbXSwiZXh0Ijp\
		0cnVlLCJrdHkiOiJFQyIsIngiOiJoeHpiSWh6SUJza3A5ZkZFUmJSQ2RfOU1fbWYxNElqaDZhcnNoVX\
		NkcEEyWno5ejZZNUs4NHpZR2I4b2FHemNUIiwieSI6ImJrMGRaNWhpelZ0TF9hN2hNejBjTUduNjhIR\
		jZFdWlyNHdlclNkTFV5QWd2NWUzVzNYSG5sdHJ2VlRyU3pzUWYiLCJjcnYiOiJQLTM4NCJ9LCJhcHUi\
		OiIiLCJhcHYiOiIifQ..pu3Q1nR_yvgRAapG.4zW0xm0JPxbcvZ66R-Mn3k841lHelDQfaUvsZZAtWs\
		L2w4FMi6H_uu6ArAWYLtNREa_zfcPuyuJsFferYPSNRUWt4OW6aWs-l_wfo7G1ceEVxztQXzQiwD30U\
		TA8OOdPcUuFfEq2-d9217jezrcyO6m6FjyssEZIrnRArUPWKzGdghXccGkkf0LTZcGJoHeKal-RtyP8\
		PfvEAWTjSOCpBlSdUJ-1JL3tyd97uVFNaVuH3i7vvcMoUP_bdr0XW3rvRgaeC6X4daPLUvR1hK5Msut\
		QMtM2vpFghS_zZxIQRqz3B2ECxa9Bjxhmn8kLX5heZ8fq3lH-bmJp1DxzZ4V1RkWk.yVwXG9yARa5Ih\
		q2koh2NbQ
		""")

		let data = try XCTUnwrap(Data(base64Encoded: devicePrivKey))
		let privateKey = try P384.KeyAgreement.PrivateKey(pkcs8DerRepresentation: data)
		let userKey = try JWEHelper.decryptUserKey(jwe: jwe, privateKey: privateKey)

		let x = userKey.x963Representation[1 ..< 49]
		let y = userKey.x963Representation[49 ..< 97]
		let k = userKey.x963Representation[97 ..< 145]

		// PKSCS #8: MIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDDCi4K1Ts3DgTz/ufkLX7EGMHjGpJv+WJmFgyzLwwaDFSfLpDw0Kgf3FKK+LAsV8r+hZANiAARLOtFebIjxVYUmDV09Q1sVxz2Nm+NkR8fu6UojVSRcCW13tEZatx8XGrIY9zC7oBCEdRqDc68PMSvS5RA0Pg9cdBNc/kgMZ1iEmEv5YsqOcaNADDSs0bLlXb35pX7Kx5Y=
		// see: (crypto.spec.ts) in the Hub Frontend
		XCTAssertEqual(x.base64URLEncodedString(), "SzrRXmyI8VWFJg1dPUNbFcc9jZvjZEfH7ulKI1UkXAltd7RGWrcfFxqyGPcwu6AQ")
		XCTAssertEqual(y.base64URLEncodedString(), "hHUag3OvDzEr0uUQND4PXHQTXP5IDGdYhJhL-WLKjnGjQAw0rNGy5V29-aV-yseW")
		XCTAssertEqual(k.base64URLEncodedString(), "wouCtU7Nw4E8_7n5C1-xBjB4xqSb_liZhYMsy8MGgxUny6Q8NCoH9xSiviwLFfK_")
	}

	func testDecryptUserKeyECDHESWrongKey() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrZXlfb3BzIjpbXSwiZXh0Ijp\
		0cnVlLCJrdHkiOiJFQyIsIngiOiJoeHpiSWh6SUJza3A5ZkZFUmJSQ2RfOU1fbWYxNElqaDZhcnNoVX\
		NkcEEyWno5ejZZNUs4NHpZR2I4b2FHemNUIiwieSI6ImJrMGRaNWhpelZ0TF9hN2hNejBjTUduNjhIR\
		jZFdWlyNHdlclNkTFV5QWd2NWUzVzNYSG5sdHJ2VlRyU3pzUWYiLCJjcnYiOiJQLTM4NCJ9LCJhcHUi\
		OiIiLCJhcHYiOiIifQ..pu3Q1nR_yvgRAapG.4zW0xm0JPxbcvZ66R-Mn3k841lHelDQfaUvsZZAtWs\
		L2w4FMi6H_uu6ArAWYLtNREa_zfcPuyuJsFferYPSNRUWt4OW6aWs-l_wfo7G1ceEVxztQXzQiwD30U\
		TA8OOdPcUuFfEq2-d9217jezrcyO6m6FjyssEZIrnRArUPWKzGdghXccGkkf0LTZcGJoHeKal-RtyP8\
		PfvEAWTjSOCpBlSdUJ-1JL3tyd97uVFNaVuH3i7vvcMoUP_bdr0XW3rvRgaeC6X4daPLUvR1hK5Msut\
		QMtM2vpFghS_zZxIQRqz3B2ECxa9Bjxhmn8kLX5heZ8fq3lH-bmJp1DxzZ4V1RkWk.yVwXG9yARa5Ih\
		q2koh2NbQ
		""")

		let data = try XCTUnwrap(Data(base64Encoded: userPrivKey))
		let privateKey = try P384.KeyAgreement.PrivateKey(pkcs8DerRepresentation: data)

		XCTAssertThrowsError(try JWEHelper.decryptUserKey(jwe: jwe, privateKey: privateKey)) { error in
			guard case JOSESwiftError.decryptingFailed = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	func testDecryptUserKeyPBES2() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJQQkVTMi1IUzUxMitBMjU2S1ciLCJlbmMiOiJBMjU2R0NNIiwicDJzIjoiT3hMY0Q\
		xX1pCODc1c2hvUWY2Q1ZHQSIsInAyYyI6MTAwMCwiYXB1IjoiIiwiYXB2IjoiIn0.FD4fcrP4Pb\
		aKOQ9ZfXl0gpMM6Fa2rfqAvL0K5ZyYUiVeHCNV-A02Rg.urT1ShSv6qQxh8X7.gEqAiUWD98a2E\
		P7ITCPTw4DJo6-BpqrxA73D6gNIj9z4d1hN-EP99Q4mWBWLH97H8ugbG5rGsm8xsjsBqpWORQqF\
		mJZR2AhlPiwFaC7n_MDDBupSy_swDnCfj731Lal297IP5WbkFcmozKsyhmwdkctxjf_VHA.fJki\
		kDjUaxwUKqpvT7qaAQ
		""")

		let userKey = try JWEHelper.decryptUserKey(jwe: jwe, setupCode: "123456")

		let x = userKey.x963Representation[1 ..< 49]
		let y = userKey.x963Representation[49 ..< 97]
		let k = userKey.x963Representation[97 ..< 145]

		// PKSCS #8: ME8CAQAwEAYHKoZIzj0CAQYFK4EEACIEODA2AgEBBDEA6QybmBitf94veD5aCLr7nlkF5EZpaXHCfq1AXm57AKQyGOjTDAF9EQB28fMywTDQ
		// see: (jwe.spec.ts) in the Hub Frontend
		XCTAssertEqual(x.base64URLEncodedString(), "RxQR-NRN6Wga01370uBBzr2NHDbKIC56tPUEq2HX64RhITGhii8Zzbkb1HnRmdF0")
		XCTAssertEqual(y.base64URLEncodedString(), "aq6uqmUy4jUhuxnKxsv59A6JeK7Unn-mpmm3pQAygjoGc9wrvoH4HWJSQYUlsXDu")
		XCTAssertEqual(k.base64URLEncodedString(), "6QybmBitf94veD5aCLr7nlkF5EZpaXHCfq1AXm57AKQyGOjTDAF9EQB28fMywTDQ")
	}

	func testDecryptUserKeyPBES2WrongKey() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJQQkVTMi1IUzUxMitBMjU2S1ciLCJlbmMiOiJBMjU2R0NNIiwicDJzIjoiT3hMY0Q\
		xX1pCODc1c2hvUWY2Q1ZHQSIsInAyYyI6MTAwMCwiYXB1IjoiIiwiYXB2IjoiIn0.FD4fcrP4Pb\
		aKOQ9ZfXl0gpMM6Fa2rfqAvL0K5ZyYUiVeHCNV-A02Rg.urT1ShSv6qQxh8X7.gEqAiUWD98a2E\
		P7ITCPTw4DJo6-BpqrxA73D6gNIj9z4d1hN-EP99Q4mWBWLH97H8ugbG5rGsm8xsjsBqpWORQqF\
		mJZR2AhlPiwFaC7n_MDDBupSy_swDnCfj731Lal297IP5WbkFcmozKsyhmwdkctxjf_VHA.fJki\
		kDjUaxwUKqpvT7qaAQ
		""")

		XCTAssertThrowsError(try JWEHelper.decryptUserKey(jwe: jwe, setupCode: "654321")) { error in
			guard case JOSESwiftError.decryptingFailed = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	func testDecryptVaultKey() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlA\
		tMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6IllUcEY3bGtTc3JvZVVUVFdCb21LNzBTN0\
		FhVTJyc0ptMURpZ1ZzbjRMY2F5eUxFNFBabldkYmFVcE9jQVV5a1ciLCJ5IjoiLU5pS3loUktjSk52N\
		m02Z0ZJUWc4cy1Xd1VXUW9uT3A5dkQ4cHpoa2tUU3U2RzFlU2FUTVlhZGltQ2Q4V0ExMSJ9LCJhcHUi\
		OiIiLCJhcHYiOiIifQ..BECWGzd9UvhHcTJC.znt4TlS-qiNEjxiu2v-du_E1QOBnyBR6LCt865SHxD\
		-kwRc1JwX_Lq9XVoFj2GnK9-9CgxhCLGurg5Jt9g38qv2brGAzWL7eSVeY1fIqdO_kUhLpGslRTN6h2\
		U0NHJi2-iE.WDVI2kOk9Dy3PWHyIg8gKA
		""")

		let privateKey = try Self.importedPrivKey.get()
		let masterkey = try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)

		let expectedEncKey = [UInt8](repeating: 0x55, count: 32)
		let expectedMacKey = [UInt8](repeating: 0x77, count: 32)

		XCTAssertEqual(masterkey.rawKey, expectedEncKey + expectedMacKey)
	}

	func testDecryptVaultKeyECDHESA256KW() throws {
		let jwe = try JWE(compactSerialization: Self.vaultKeyECDHESA256KW)

		let data = try XCTUnwrap(Data(base64Encoded: userPrivKey))
		let privateKey = try P384.KeyAgreement.PrivateKey(pkcs8DerRepresentation: data)
		let masterkey = try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)

		let expectedEncKey = [UInt8](repeating: 0x55, count: 32)
		let expectedMacKey = [UInt8](repeating: 0x77, count: 32)

		XCTAssertEqual(masterkey.rawKey, expectedEncKey + expectedMacKey)
	}

	func testDecryptVaultKeyECDHESA256KWWrongKey() throws {
		let jwe = try JWE(compactSerialization: Self.vaultKeyECDHESA256KW)

		let data = try XCTUnwrap(Data(base64Encoded: devicePrivKey))
		let privateKey = try P384.KeyAgreement.PrivateKey(pkcs8DerRepresentation: data)

		XCTAssertThrowsError(try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)) { error in
			guard case JOSESwiftError.decryptingFailed = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	func testDecryptInvalidVaultKey_wrongKey() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6ImdodGR3VnNoUU8wRGFBdjVBOXBiZ1NCTW0yYzZKWVF4dkloR3p6RVdQTncxczZZcEFYeTRQTjBXRFJUWExtQ2wiLCJ5IjoiN3Rncm1Gd016NGl0ZmVQNzBndkpLcjRSaGdjdENCMEJHZjZjWE9WZ2M0bjVXMWQ4dFgxZ1RQakdrczNVSm1zUiJ9LCJhcHUiOiIiLCJhcHYiOiIifQ..x6JWRGSojUJUJYpp.5BRuzcaV.lLIhGH7Wz0n_iTBAubDFZA
		""")

		let privateKey = try Self.importedPrivKey.get()

		XCTAssertThrowsError(try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)) { error in
			guard case JOSESwiftError.decryptingFailed = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	func testDecryptInvalidVaultKey_payloadIsNotJSON() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6IkM2bWhsNE5BTHhEdHMwUlFlNXlyZWxQVDQyOGhDVzJNeUNYS3EwdUI0TDFMdnpXRHhVaVk3YTdZcEhJakJXcVoiLCJ5IjoiakM2dWc1NE9tbmdpNE9jUk1hdkNrczJpcFpXQjdkUmotR3QzOFhPSDRwZ2tpQ0lybWNlUnFxTnU3Z0c3Qk1yOSJ9LCJhcHUiOiIiLCJhcHYiOiIifQ..HNJJghL-SvERFz2v.N0z8YwFg.rYw29iX4i8XujdM4P4KKWg
		""")

		let privateKey = try Self.importedPrivKey.get()

		XCTAssertThrowsError(try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)) { error in
			guard case DecodingError.dataCorrupted = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	func testDecryptInvalidVaultKey_jsonDoesNotContainKey() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6InB3R05vcXRnY093MkJ6RDVmSnpBWDJvMzUwSWNsY3A5cFdVTHZ5VDRqRWVCRWdCc3hhTVJXQ1ZyNlJMVUVXVlMiLCJ5IjoiZ2lIVEE5MlF3VU5lbmg1OFV1bWFfb09BX3hnYmFDVWFXSlRnb3Z4WjU4R212TnN4eUlQRElLSm9WV1h5X0R6OSJ9LCJhcHUiOiIiLCJhcHYiOiIifQ..jDbzdI7d67_cUjGD.01BPnMq_tQ.aG_uFA6FYqoPS64QAJ4VBQ
		""")

		let privateKey = try Self.importedPrivKey.get()

		XCTAssertThrowsError(try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)) { error in
			guard case DecodingError.keyNotFound = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	func testDecryptInvalidVaultKey_jsonKeyIsNotAString() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6IkJyYm9UQkl5Y0NDUEdJQlBUekU2RjBnbTRzRjRCamZPN1I0a2x0aWlCaThKZkxxcVdXNVdUSVBLN01yMXV5QVUiLCJ5IjoiNUpGVUI0WVJiYjM2RUZpN2Y0TUxMcFFyZXd2UV9Tc3dKNHRVbFd1a2c1ZU04X1ZyM2pkeml2QXI2WThRczVYbSJ9LCJhcHUiOiIiLCJhcHYiOiIifQ..QEq4Z2m6iwBx2ioS.IBo8TbKJTS4pug.61Z-agIIXgP8bX10O_yEMA
		""")

		let privateKey = try Self.importedPrivKey.get()

		XCTAssertThrowsError(try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)) { error in
			guard case DecodingError.typeMismatch = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	func testDecryptInvalidVaultKey_invalidBase64Data() throws {
		let jwe = try JWE(compactSerialization: """
		eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6ImNZdlVFZm9LYkJjenZySE5zQjUxOGpycUxPMGJDOW5lZjR4NzFFMUQ5dk95MXRqd1piZzV3cFI0OE5nU1RQdHgiLCJ5IjoiaWRJekhCWERzSzR2NTZEeU9yczJOcDZsSG1zb29fMXV0VTlzX3JNdVVkbkxuVXIzUXdLZkhYMWdaVXREM1RKayJ9LCJhcHUiOiIiLCJhcHYiOiIifQ..0VZqu5ei9U3blGtq.eDvhU6drw7mIwvXu6Q.f05QnhI7JWG3IYHvexwdFQ
		""")

		let privateKey = try Self.importedPrivKey.get()

		XCTAssertThrowsError(try JWEHelper.decryptVaultKey(jwe: jwe, with: privateKey)) { error in
			guard case JWEHelperError.invalidMasterkeyPayload = error else {
				XCTFail("Unexpected error: \(error)")
				return
			}
		}
	}

	private func p384PKCS8Key(privateNumber: Data) -> Data {
		return Data([0x30, 0x4E, 0x02, 0x01, 0x00, 0x30, 0x10, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22, 0x04, 0x37, 0x30, 0x35, 0x02, 0x01, 0x01, 0x04, 0x30]) + privateNumber
	}
}
