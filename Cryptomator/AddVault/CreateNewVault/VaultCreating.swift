//
//  VaultCreating.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

protocol VaultCreating {
	func showRecoveryKey(_ recoveryKey: String, forVaultWithName name: String, vaultUID: String)
}
