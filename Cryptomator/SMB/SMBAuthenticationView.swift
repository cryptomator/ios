//
//  SMBAuthenticationView.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import SwiftUI

struct SMBAuthenticationView: View {
	enum Fields: CaseIterable {
		case server
		case username
		case password
	}

	@ObservedObject var viewModel: SMBAuthenticationViewModel
	@FocusState private var focusedField: Fields?

	var body: some View {
		Form {
			SwiftUI.Section {
				TextField(LocalizedString.getValue("serverAuthentication.server"), text: $viewModel.server)
					.keyboardType(.URL)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.textContentType(.URL)
					.focused($focusedField, equals: .server)

				TextField(LocalizedString.getValue("common.cells.username"), text: $viewModel.username)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.textContentType(.username)
					.focused($focusedField, equals: .username)

				SecureField(LocalizedString.getValue("common.cells.password"), text: $viewModel.password)
					.focused($focusedField, equals: .password)
			}

			if viewModel.showsShare {
				SwiftUI.Section {
					Button {
						viewModel.showShares()
					} label: {
						HStack {
							LabeledContent(LocalizedString.getValue("smbAuthentication.share"), value: viewModel.share)
							Image(systemName: "chevron.forward")
								.font(.footnote.weight(.semibold))
								.foregroundStyle(.tertiary)
								.accessibilityHidden(true)
						}
					}
					.tint(.primary)
				}
			}
		}
		.setListBackgroundColor(.cryptomatorBackground)
		.onAppear { focusedField = .server }
		.onSubmit {
			if let nextField = focusedField?.next() {
				focusedField = nextField
			} else {
				viewModel.logInIfReady()
			}
		}
	}
}

struct SMBAuthenticationView_Previews: PreviewProvider {
	static var previews: some View {
		SMBAuthenticationView(viewModel: SMBAuthenticationViewModel())
	}
}
