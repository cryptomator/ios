//
//  RecoveryKeyViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

class RecoveryKeyViewModel: ObservableObject {
	let title = LocalizedString.getValue("recoveryKey.title")
	let recoveryKey: String
	let doneButtonTitle: String
	let remindsToSave: Bool
	let canPrint = UIPrintInteractionController.isPrintingAvailable
	var description: String {
		return String(format: LocalizedString.getValue("recoveryKey.description"), vaultName)
	}

	var needsSaveReminder: Bool {
		return remindsToSave && !isCopied && !isPrinted
	}

	@Published private(set) var isCopied = false

	private static let pasteboardLifetime: TimeInterval = 5 * 60
	private let vaultName: String
	private let pasteboard: UIPasteboard
	private let printController: UIPrintInteractionController
	private var isPrinted = false

	init(vaultName: String, recoveryKey: String, doneButtonTitle: String, remindsToSave: Bool, pasteboard: UIPasteboard = .general, printController: UIPrintInteractionController = .shared) {
		self.vaultName = vaultName
		self.recoveryKey = recoveryKey
		self.doneButtonTitle = doneButtonTitle
		self.remindsToSave = remindsToSave
		self.pasteboard = pasteboard
		self.printController = printController
	}

	func copy() {
		pasteboard.setObjects([recoveryKey], localOnly: false, expirationDate: Date(timeIntervalSinceNow: RecoveryKeyViewModel.pasteboardLifetime))
		isCopied = true
		UIAccessibility.post(notification: .announcement, argument: LocalizedString.getValue("recoveryKey.copied.footer"))
	}

	func printRecoveryKey() {
		let printInfo = UIPrintInfo.printInfo()
		printInfo.jobName = title
		let heading = String(format: LocalizedString.getValue("recoveryKey.printout.heading"), vaultName)
		let formatter = UISimpleTextPrintFormatter(text: "\(heading)\n\n\(recoveryKey)")
		formatter.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
		formatter.perPageContentInsets = UIEdgeInsets(top: 72, left: 72, bottom: 72, right: 72)
		printController.printInfo = printInfo
		printController.printFormatter = formatter
		printController.present(animated: true) { [weak self] _, completed, _ in
			if completed {
				self?.isPrinted = true
			}
		}
	}
}
