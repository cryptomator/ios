//
//  VaultConfigFileError.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Foundation
import JOSESwift

public enum VaultConfigFileError: LocalizedError {
	case unreadable
	case keyMismatch

	public var errorDescription: String? {
		switch self {
		case .unreadable:
			return LocalizedString.getValue("vaultConfigFile.error.unreadable")
		case .keyMismatch:
			return LocalizedString.getValue("vaultConfigFile.error.keyMismatch")
		}
	}
}

public extension UnverifiedVaultConfig {
	/// The parser's errors don't tell the user which file is damaged, so all of them become `VaultConfigFileError.unreadable`.
	static func parse(_ vaultConfigToken: Data) throws -> UnverifiedVaultConfig {
		do {
			return try UnverifiedVaultConfig(token: vaultConfigToken)
		} catch {
			DDLogError("Reading a vault config failed with error: \(error)")
			throw VaultConfigFileError.unreadable
		}
	}
}

extension UnverifiedVaultConfig {
	/// The verifier's errors have no readable text, so this throws errors that have one.
	func createVaultProvider(masterkey: Masterkey, vaultPath: CloudPath, with provider: CloudProvider) throws -> CloudProvider {
		do {
			return try VaultProviderFactory.createVaultProvider(from: self, masterkey: masterkey, vaultPath: vaultPath, with: provider)
		} catch let error as JOSESwiftError {
			DDLogError("Verifying a vault config failed with error: \(error)")
			throw VaultConfigFileError.keyMismatch
		} catch VaultConfigError.unsupportedAlgorithm {
			throw VaultProviderFactoryError.unsupportedVaultConfig
		}
	}
}
