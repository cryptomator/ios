//
//  VaultPasswordChanging.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 29.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCryptoLib
import Foundation

protocol VaultPasswordChanging {
	func verifiedCurrentPassword(_ currentPassword: String)
	func rejectedCurrentPassword()
	func verifiedRecoveryKey(_ masterkey: Masterkey)
	func changedPassword()
}
