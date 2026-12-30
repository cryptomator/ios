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
import UIKit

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

	/// Whether someone who accepted to lose these files also accepted to lose `unsentFiles`. The alert for an unknown number warns of lost files whatever their number is.
	func covers(_ unsentFiles: UnsentFiles) -> Bool {
		switch (self, unsentFiles) {
		case (.unknown, _):
			return true
		case let (.count(acceptedCount), .count(count)):
			return count <= acceptedCount
		case (.count, .unknown):
			return false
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

extension UIViewController {
	/// Counts again once the user agreed, because a file can be saved while the alert is open. Asks again if more files would be lost than the alert said, or if their number is no longer known.
	/// - Returns: The files whose loss the user accepted, or `nil` if the removal must not happen.
	func confirmRemoval(buttonTitle: String, countUnsentFiles: () async -> UnsentFiles, makeAlert: (UnsentFiles) -> ListViewModelAlertContent) async -> UnsentFiles? {
		var toldFiles = await lockScreen { await countUnsentFiles() }
		while await askForRemoval(with: makeAlert(toldFiles), buttonTitle: buttonTitle) {
			guard toldFiles != .unknown else {
				return toldFiles
			}
			let unsentFiles = await lockScreen { await countUnsentFiles() }
			if toldFiles.covers(unsentFiles) {
				return toldFiles
			}
			toldFiles = unsentFiles
		}
		return nil
	}

	private func askForRemoval(with alert: ListViewModelAlertContent, buttonTitle: String) async -> Bool {
		return await presentAlert(title: alert.title,
		                          message: alert.message,
		                          buttons: [
		                          	AlertButton(title: buttonTitle, style: .destructive, value: true),
		                          	AlertButton(title: LocalizedString.getValue("common.button.cancel"), style: .cancel, value: false)
		                          ]) ?? false
	}
}
