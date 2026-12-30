//
//  SFTPAuthenticationView.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import SwiftUI
import UniformTypeIdentifiers

struct SFTPAuthenticationView: View {
	enum Fields {
		case server
		case username
		case password
		case passphrase
		case startFolder
	}

	@ObservedObject var viewModel: SFTPAuthenticationViewModel
	@FocusState private var focusedField: Fields?
	@State private var isChoosingFile = false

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
			}

			SwiftUI.Section {
				Picker("", selection: $viewModel.method) {
					Text(LocalizedString.getValue("common.cells.password")).tag(SFTPAuthenticationViewModel.Method.password)
					Text(LocalizedString.getValue("sftpAuthentication.privateKey")).tag(SFTPAuthenticationViewModel.Method.privateKey)
				}
				.pickerStyle(.segmented)
				.labelsHidden()

				switch viewModel.method {
				case .password:
					SecureField(LocalizedString.getValue("common.cells.password"), text: $viewModel.password)
						.focused($focusedField, equals: .password)
				case .privateKey:
					privateKeyRows
				}
			}

			if viewModel.method == .privateKey, let publicKey = viewModel.publicKey {
				publicKeySection(publicKey)
			}

			SwiftUI.Section {
				TextField(LocalizedString.getValue("sftpAuthentication.startFolder"), text: $viewModel.startFolder)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.focused($focusedField, equals: .startFolder)
			}
		}
		.setListBackgroundColor(.cryptomatorBackground)
		.onAppear { focusedField = .server }
		.onSubmit {
			if let nextField = nextField(after: focusedField) {
				focusedField = nextField
			} else {
				viewModel.logInIfReady()
			}
		}
		.fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.item]) { result in
			Task { await viewModel.importPrivateKey(result) }
		}
	}

	@ViewBuilder
	private var privateKeyRows: some View {
		if viewModel.privateKey.isEmpty {
			Button(LocalizedString.getValue("sftpAuthentication.privateKey.create")) {
				viewModel.createPrivateKey()
				// The keyboard would cover the public key.
				focusedField = nil
			}
			Button(LocalizedString.getValue("sftpAuthentication.privateKey.chooseFile")) {
				isChoosingFile = true
			}
			PasteButton(payloadType: String.self) { texts in
				Task { @MainActor in
					viewModel.pastePrivateKey(texts.first ?? "")
				}
			}
		} else {
			Label {
				Text(LocalizedString.getValue("sftpAuthentication.privateKey.added"))
			} icon: {
				Image(systemName: "key.fill")
					.foregroundStyle(.secondary)
			}
			if viewModel.publicKey == nil {
				SecureField(LocalizedString.getValue("sftpAuthentication.passphrase"), text: $viewModel.passphrase)
					.focused($focusedField, equals: .passphrase)
			}
			Button(LocalizedString.getValue("sftpAuthentication.privateKey.remove"), role: .destructive) {
				viewModel.removePrivateKey()
			}
		}
	}

	private func publicKeySection(_ publicKey: String) -> some View {
		SwiftUI.Section {
			// Not selectable, because the text on screen isn't the exact key.
			Text(publicKey.withoutHyphenation)
				.font(.footnote.monospaced())
			Button(LocalizedString.getValue("sftpAuthentication.publicKey.copy")) {
				UIPasteboard.general.string = publicKey
			}
			ShareLink(LocalizedString.getValue("sftpAuthentication.publicKey.share"), item: publicKey)
				.labelStyle(.titleOnly)
		} header: {
			Text(LocalizedString.getValue("sftpAuthentication.publicKey"))
		} footer: {
			Text(LocalizedString.getValue("sftpAuthentication.publicKey.footer"))
		}
	}

	/// Skips the fields that aren't shown.
	private func nextField(after field: Fields?) -> Fields? {
		switch field {
		case .server:
			return .username
		case .username:
			switch viewModel.method {
			case .password:
				return .password
			case .privateKey:
				return viewModel.privateKey.isEmpty || viewModel.publicKey != nil ? .startFolder : .passphrase
			}
		case .password, .passphrase:
			return .startFolder
		case .startFolder, nil:
			return nil
		}
	}
}

struct SFTPAuthenticationView_Previews: PreviewProvider {
	static var previews: some View {
		SFTPAuthenticationView(viewModel: SFTPAuthenticationViewModel())
	}
}
