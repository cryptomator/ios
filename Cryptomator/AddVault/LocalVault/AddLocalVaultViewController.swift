//
//  AddLocalVaultViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 28.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

class AddLocalVaultViewController: LocalFileSystemAuthenticationViewController {
	typealias AddLocalVaultViewModel = LocalFileSystemAuthenticationViewModelProtocol & LocalFileSystemVaultInstallingViewModelProtocol
	let viewModel: AddLocalVaultViewModel

	init(viewModel: AddLocalVaultViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel)
	}

	func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		let credential: LocalFileSystemCredential
		do {
			credential = try viewModel.userPicked(urls: urls)
		} catch {
			coordinator?.handleError(error, for: self)
			return
		}
		let addVaultTask = Task { try await viewModel.addVault(for: credential) }
		Task {
			// The document picker is still being dismissed.
			let presentingViewController = await settledPresentingViewController()
			do {
				let result = try await showingProgressIfSlow(on: presentingViewController) {
					try await addVaultTask.value
				}
				coordinator?.showPasswordScreen(for: result)
			} catch {
				coordinator?.validationFailed(with: error, at: self)
			}
		}
	}

	/// Waits before it shows the HUD, because most folders are read faster than that and a shown HUD stays for at least a second. Opening an existing vault also goes on with a HUD of its own.
	private func showingProgressIfSlow<T>(on presentingViewController: UIViewController, operation: () async throws -> T) async throws -> T {
		let hud = ProgressHUD()
		let showHUDTask = Task {
			try await Task.sleep(for: .seconds(0.5))
			hud.show(text: nil, presentingViewController: presentingViewController)
		}
		defer {
			showHUDTask.cancel()
			if case .success = await showHUDTask.result {
				await hud.dismiss(animated: true)
			}
		}
		return try await operation()
	}
}
