//
//  RecoveryKeyView.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import SwiftUI

struct RecoveryKeyView: View {
	@ObservedObject var viewModel: RecoveryKeyViewModel
	let onSave: () -> Void

	var body: some View {
		List {
			SwiftUI.Section {
				// Not selectable, because the system's own copy action would skip the expiration date.
				Text(viewModel.recoveryKey)
					.font(.body.monospaced())
			} header: {
				Text(viewModel.description)
					.textCase(nil)
					.padding(.top)
			} footer: {
				Text(LocalizedString.getValue("recoveryKey.footer"))
			}
			SwiftUI.Section {
				Button(LocalizedString.getValue("recoveryKey.button.save"), action: onSave)
					.disabled(viewModel.isSaving)
				Button(LocalizedString.getValue(viewModel.isCopied ? "recoveryKey.button.copied" : "recoveryKey.button.copy"), action: viewModel.copy)
				if viewModel.canPrint {
					Button(LocalizedString.getValue("recoveryKey.button.print"), action: viewModel.printRecoveryKey)
				}
			} footer: {
				VStack(alignment: .leading, spacing: 8) {
					if viewModel.isSaved {
						Text(LocalizedString.getValue("recoveryKey.saved.footer"))
					}
					if viewModel.isCopied {
						Text(LocalizedString.getValue("recoveryKey.copied.footer"))
					}
				}
			}
		}
		.listStyle(.insetGrouped)
		.setListBackgroundColor(.cryptomatorBackground)
		.tint(.cryptomatorPrimary)
	}
}

struct RecoveryKeyView_Previews: PreviewProvider {
	static var previews: some View {
		RecoveryKeyView(viewModel: RecoveryKeyViewModel(vaultName: "Work", recoveryKey: "pathway lift abuse plenty export texture gentleman landscape beyond ceiling around leaf", passwordManagerEntry: .recoveryKey(vaultName: "Work", vaultID: "3F2A"), doneButtonTitle: "Done", remindsToSave: false), onSave: {})
	}
}
