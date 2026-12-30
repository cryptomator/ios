//
//  UnsentFiles.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import FileProvider
import Foundation

/// The files whose current contents never reached the cloud and are deleted with their vault.
enum UnsentFiles: Equatable {
	case count(Int)
	case unknown

	static var replyTimeout = Duration.seconds(3)

	/// - Parameter key: The localized text for a removal that deletes nothing but local copies.
	func removalMessage(forKey key: String) -> String {
		switch self {
		case .count(0):
			return LocalizedString.getValue(key)
		case let .count(count):
			return String.localizedStringWithFormat(LocalizedString.getValue("\(key).unsentFiles"), count)
		case .unknown:
			return LocalizedString.getValue("\(key).unknownUnsentFiles")
		}
	}
}

@MainActor
extension FileProviderConnector {
	/// The number is unknown if any of the vaults doesn't report its own in time.
	func countUnsentFiles(inVaultsWithUIDs vaultUIDs: [String]) async -> UnsentFiles {
		let counts = vaultUIDs.map { vaultUID in
			Task {
				await callWithDeadline(serviceName: .uploadRetryingService, domainIdentifier: NSFileProviderDomainIdentifier(vaultUID), timeout: UnsentFiles.replyTimeout, fallback: Int?.none) { (proxy: UploadRetrying, reply) in
					proxy.countUnsentFiles { reply($0?.intValue) }
				}
			}
		}
		var sum = 0
		for count in counts {
			guard let count = await count.value else {
				return .unknown
			}
			sum += count
		}
		return .count(sum)
	}
}
