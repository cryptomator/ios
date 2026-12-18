//
//  S3AuthenticationView.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 28.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import SwiftUI

struct S3AuthenticationView: View {
	@FocusState private var focusedField: S3LoginField?
	@ObservedObject var viewModel: S3AuthenticationViewModel
	var body: some View {
		Form {
			SwiftUI.Section {
				TextField(LocalizedString.getValue("s3Authentication.displayName"),
				          text: $viewModel.displayName)
					.focused($focusedField, equals: .displayName)
					.autocorrectionDisabled()
					.textInputAutocapitalization(.never)

				TextField(LocalizedString.getValue("s3Authentication.accessKey"),
				          text: $viewModel.accessKey)
					.focused($focusedField, equals: .accessKey)
					.autocorrectionDisabled()
					.textInputAutocapitalization(.never)

				SecureField(LocalizedString.getValue("s3Authentication.secretKey"),
				            text: $viewModel.secretKey)
					.focused($focusedField, equals: .secretKey)
					.autocorrectionDisabled()
					.textInputAutocapitalization(.never)

				TextField(LocalizedString.getValue("s3Authentication.existingBucket"),
				          text: $viewModel.existingBucket)
					.focused($focusedField, equals: .existingBucket)
					.autocorrectionDisabled()
					.textInputAutocapitalization(.never)

				endpointFields
			} footer: {
				if let hint = viewModel.hint {
					Text(hint)
				}
			}

			if viewModel.showsPathStyleSwitch {
				SwiftUI.Section {
					Toggle(LocalizedString.getValue("s3Authentication.forcePathStyle"), isOn: $viewModel.forcePathStyle)
				} footer: {
					Text(LocalizedString.getValue("s3Authentication.forcePathStyle.footer"))
				}
			}
		}
		.setListBackgroundColor(.cryptomatorBackground)
		.onAppear { focusedField = .displayName }
		.onSubmit {
			if let nextField = focusedField?.next(where: isVisible) {
				focusedField = nextField
			} else {
				viewModel.saveS3CredentialIfReady()
			}
		}
	}

	@ViewBuilder
	private var endpointFields: some View {
		if viewModel.showsServerField {
			TextField(LocalizedString.getValue("s3Authentication.server"),
			          text: $viewModel.server)
				.focused($focusedField, equals: .server)
				.autocorrectionDisabled()
				.textInputAutocapitalization(.never)
				.keyboardType(.URL)
				.textContentType(.URL)
		}

		if viewModel.showsAccountIDField {
			TextField(LocalizedString.getValue("s3Authentication.accountID"),
			          text: $viewModel.accountID)
				.focused($focusedField, equals: .accountID)
				.autocorrectionDisabled()
				.textInputAutocapitalization(.never)
				.keyboardType(.asciiCapable)
		}

		if viewModel.showsChoiceField {
			Picker(viewModel.choiceLabel, selection: $viewModel.choice) {
				Text("").tag(S3Choice?.none)
				ForEach(viewModel.choices, id: \.self) { choice in
					Text(choice).tag(Optional(S3Choice.listed(choice)))
				}
				Text(LocalizedString.getValue("s3Authentication.otherChoice")).tag(Optional(S3Choice.other))
			}
			.pickerStyle(.menu)
		}

		if viewModel.showsOtherChoiceField {
			TextField(viewModel.otherChoicePlaceholder,
			          text: $viewModel.otherChoice)
				.focused($focusedField, equals: .otherChoice)
				.autocorrectionDisabled()
				.textInputAutocapitalization(.never)
				.keyboardType(.asciiCapable)
		}

		if viewModel.showsEndpointFields {
			TextField(LocalizedString.getValue("s3Authentication.endpoint"),
			          text: $viewModel.endpoint)
				.focused($focusedField, equals: .endpoint)
				.autocorrectionDisabled()
				.textInputAutocapitalization(.never)
				.keyboardType(.URL)
				.textContentType(.URL)

			TextField(LocalizedString.getValue("s3Authentication.region"),
			          text: $viewModel.region)
				.focused($focusedField, equals: .region)
				.autocorrectionDisabled()
				.textInputAutocapitalization(.never)
		}
	}

	private func isVisible(_ field: S3LoginField) -> Bool {
		switch field {
		case .displayName, .accessKey, .secretKey, .existingBucket:
			return true
		case .server:
			return viewModel.showsServerField
		case .accountID:
			return viewModel.showsAccountIDField
		case .otherChoice:
			return viewModel.showsOtherChoiceField
		case .endpoint, .region:
			return viewModel.showsEndpointFields
		}
	}
}

struct S3LoginView_Previews: PreviewProvider {
	static var previews: some View {
		S3AuthenticationView(viewModel: .init(credentialManager: S3CredentialManager.demo))
		S3AuthenticationView(viewModel: .init(type: .akamai, credentialManager: S3CredentialManager.demo))
	}
}

enum S3LoginField: CaseIterable, Hashable {
	case displayName
	case accessKey
	case secretKey
	case existingBucket
	case server
	case accountID
	case otherChoice
	case endpoint
	case region
}
