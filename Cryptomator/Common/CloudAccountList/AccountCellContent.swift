//
//  AccountCellContent.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 20.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Foundation

class AccountCellContent: TableViewCellViewModel {
	let mainLabelText: String
	let detailLabelText: String?
	let isMissingCredential: Bool
	let warningText: String?

	init(mainLabelText: String, detailLabelText: String?, isMissingCredential: Bool = false, warningText: String? = nil) {
		self.mainLabelText = mainLabelText
		self.detailLabelText = detailLabelText
		self.isMissingCredential = isMissingCredential
		self.warningText = warningText
	}

	func withWarningText(_ warningText: String?) -> AccountCellContent {
		return AccountCellContent(mainLabelText: mainLabelText, detailLabelText: detailLabelText, isMissingCredential: isMissingCredential, warningText: warningText)
	}

	/// `==` tells apart two instances with the same content.
	func hasSameContent(as other: AccountCellContent) -> Bool {
		return hasSameLabels(as: other) && warningText == other.warningText
	}

	func hasSameLabels(as other: AccountCellContent) -> Bool {
		return mainLabelText == other.mainLabelText && detailLabelText == other.detailLabelText && isMissingCredential == other.isMissingCredential
	}

	override nonisolated func hash(into hasher: inout Hasher) {
		hasher.combine(mainLabelText)
		hasher.combine(detailLabelText)
		hasher.combine(isMissingCredential)
		hasher.combine(warningText)
	}
}
