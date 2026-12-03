//
//  WebDAVAuthentication.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 22.08.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import SwiftUI

struct WebDAVAuthentication: View {
	enum Fields: CaseIterable {
		case server
		case spaceID
		case url
		case username
		case password
	}

	@ObservedObject var viewModel: WebDAVAuthenticationViewModel
	@FocusState private var focusedField: Fields?

	var body: some View {
		Form {
			if !viewModel.variants.isEmpty {
				SwiftUI.Section(LocalizedString.getValue("webDAVAuthentication.contract")) {
					Picker(LocalizedString.getValue("webDAVAuthentication.contract"), selection: $viewModel.variant) {
						ForEach(viewModel.variants, id: \.self) { variant in
							Text(variant.displayName).tag(Optional(variant))
						}
					}
					.pickerStyle(.segmented)
				}
			}

			SwiftUI.Section {
				endpointFields

				TextField(LocalizedString.getValue("common.cells.username"), text: $viewModel.username)
					.keyboardType(.asciiCapable)
					.autocapitalization(.none)
					.disableAutocorrection(true)
					.textContentType(.username)
					.focused($focusedField, equals: .username)

				SecureField(LocalizedString.getValue("common.cells.password"), text: $viewModel.password) {
					viewModel.saveAccount()
				}
				.focused($focusedField, equals: .password)
			} footer: {
				if let hint = viewModel.hint {
					Text(hint)
				}
			}
		}
		.setListBackgroundColor(.cryptomatorBackground)
		.onAppear { focusedField = initialField }
		.onSubmit { focusedField = nextVisibleField(after: focusedField) }
	}

	@ViewBuilder
	private var endpointFields: some View {
		if viewModel.showsServerField {
			TextField(LocalizedString.getValue("webDAVAuthentication.server"), text: $viewModel.server)
				.keyboardType(.URL)
				.autocapitalization(.none)
				.disableAutocorrection(true)
				.textContentType(.URL)
				.focused($focusedField, equals: .server)
		}

		if viewModel.showsSpaceIDField {
			TextField(LocalizedString.getValue("webDAVAuthentication.spaceID"), text: $viewModel.spaceID)
				.keyboardType(.asciiCapable)
				.autocapitalization(.none)
				.disableAutocorrection(true)
				.focused($focusedField, equals: .spaceID)
		}

		if viewModel.showsURLField {
			TextField(LocalizedString.getValue("common.cells.url"), text: $viewModel.url)
				.keyboardType(.URL)
				.disableAutocorrection(true)
				.textContentType(.URL)
				.focused($focusedField, equals: .url)
		}
	}

	private var initialField: Fields? {
		Fields.allCases.first(where: isVisible)
	}

	private func nextVisibleField(after field: Fields?) -> Fields? {
		var nextField = field?.next()
		while let candidate = nextField, !isVisible(candidate) {
			nextField = candidate.next()
		}
		return nextField
	}

	private func isVisible(_ field: Fields) -> Bool {
		switch field {
		case .server:
			return viewModel.showsServerField
		case .spaceID:
			return viewModel.showsSpaceIDField
		case .url:
			return viewModel.showsURLField
		case .username, .password:
			return true
		}
	}
}

struct WebDAVAuthentication_Previews: PreviewProvider {
	static var previews: some View {
		WebDAVAuthentication(viewModel: WebDAVAuthenticationViewModel())
		WebDAVAuthentication(viewModel: WebDAVAuthenticationViewModel(type: .openCloud))
	}
}
