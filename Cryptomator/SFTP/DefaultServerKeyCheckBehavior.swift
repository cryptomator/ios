//
//  DefaultServerKeyCheckBehavior.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import UIKit

protocol DefaultServerKeyCheckBehavior {}

extension Coordinator where Self: DefaultServerKeyCheckBehavior {
	/// Lets the user trust the new key of the account's server, after which its vaults can be unlocked again.
	func checkServerKey(ofAccountWithUID accountUID: String, verifier: SFTPCredentialVerifierType = SFTPCredentialVerifier.shared, credentialManager: any ServerCredentialManaging<SFTPCredential> = ServerCredentialManager<SFTPCredential>.shared, cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared) {
		let hud = ProgressHUD()
		hud.show(text: nil, presentingViewController: navigationController)
		Task {
			do {
				guard let credential = try credentialManager.getCredential(with: accountUID) else {
					throw CloudProviderAccountError.credentialMissing
				}
				let outcome = try await ServerKeyCheck(verifier: verifier, ask: { question in
					await hud.dismiss(animated: true)
					return await self.ask(question)
				}).run(for: credential)
				switch outcome {
				case .keyIsUnchanged:
					// A vault that was busy when the user trusted the key still uses the one from before.
					cloudProviderUpdating.providerShouldUpdate(with: accountUID)
					await hud.transformToSelfDismissingSuccess()
				case let .trusted(updatedCredential):
					try credentialManager.saveCredential(updatedCredential)
					cloudProviderUpdating.providerShouldUpdate(with: accountUID)
				case .declined:
					break
				}
			} catch {
				await hud.dismiss(animated: true)
				handleError(ServerAuthenticationError.convert(error), for: navigationController)
			}
		}
	}

	private func ask(_ question: ServerKeyQuestion) async -> Bool {
		let presentingViewController = await navigationController.settledPresentingViewController()
		return await withCheckedContinuation { continuation in
			presentingViewController.present(UIAlertController(question) { continuation.resume(returning: $0) }, animated: true)
		}
	}
}
