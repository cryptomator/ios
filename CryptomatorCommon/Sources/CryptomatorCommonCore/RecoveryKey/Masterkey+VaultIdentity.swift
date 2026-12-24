//
//  Masterkey+VaultIdentity.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptoKit
import CryptomatorCryptoLib
import Foundation

extension Masterkey {
	/// The version can differ between two masterkey files of the same vault, so the MAC is recalculated for the version of a file instead of comparing the files.
	func isValidVersionMac(_ versionMac: Data, for version: UInt32) -> Bool {
		let versionData = withUnsafeBytes(of: version.bigEndian) { Data($0) }
		return HMAC<SHA256>.isValidAuthenticationCode(versionMac, authenticating: versionData, using: SymmetricKey(data: rawKey.suffix(32)))
	}
}
