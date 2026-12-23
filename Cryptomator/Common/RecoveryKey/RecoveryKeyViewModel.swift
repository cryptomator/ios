//
//  RecoveryKeyViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Dependencies
import UIKit

class RecoveryKeyViewModel: ObservableObject {
	let title = LocalizedString.getValue("recoveryKey.title")
	let recoveryKey: String
	let doneButtonTitle: String
	let remindsToSave: Bool
	let footer: String
	let canPrint = UIPrintInteractionController.isPrintingAvailable
	var description: String {
		return String(format: LocalizedString.getValue("recoveryKey.description"), vaultName)
	}

	var needsSaveReminder: Bool {
		return remindsToSave && !isSaved && !isCopied && !isPrinted
	}

	@Published private(set) var isSaving = false
	/// Also true when the person declined, because iOS doesn't report the choice.
	@Published private(set) var isSaved = false
	@Published private(set) var isCopied = false

	private static let pasteboardLifetime: TimeInterval = 5 * 60
	private let vaultName: String
	private let passwordManagerEntry: PasswordManagerEntry
	private let pasteboard: UIPasteboard
	private let printController: UIPrintInteractionController
	private var isPrinted = false
	@Dependency(\.passwordSaver) private var passwordSaver

	init(vaultName: String, recoveryKey: String, passwordManagerEntry: PasswordManagerEntry, doneButtonTitle: String, remindsToSave: Bool, canResetPassword: Bool, pasteboard: UIPasteboard = .general, printController: UIPrintInteractionController = .shared) {
		self.vaultName = vaultName
		self.recoveryKey = recoveryKey
		self.passwordManagerEntry = passwordManagerEntry
		self.doneButtonTitle = doneButtonTitle
		self.remindsToSave = remindsToSave
		self.footer = LocalizedString.getValue(canResetPassword ? "recoveryKey.footer" : "recoveryKey.footer.notResettable")
		self.pasteboard = pasteboard
		self.printController = printController
	}

	func save(in window: UIWindow) async throws {
		isSaving = true
		isSaved = false
		defer {
			isSaving = false
		}
		try await passwordSaver.save(password: recoveryKey, as: passwordManagerEntry, in: window)
		isSaved = true
		UIAccessibility.post(notification: .announcement, argument: LocalizedString.getValue("recoveryKey.saved.footer"))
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
