//
//  S3AuthenticationViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 30.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

class S3AuthenticationViewModel: ObservableObject {
	@Published var displayName = ""
	@Published var secretKey = ""
	@Published var accessKey = ""
	@Published var existingBucket = ""
	@Published var endpoint = "https://"
	@Published var region = ""
	@Published var loginState = S3LoginState.notLoggedIn

	let title = "S3"

	lazy var saveDisabled: AnyPublisher<Bool, Never> = $secretKey.combineLatest($accessKey, $existingBucket, $endpoint).combineLatest($region, $displayName)
		.map {
			let (secretKey, accessKey, existingBucket, endpoint) = $0.0
			let region = $0.1
			let displayName = $0.2
			return secretKey.isEmpty || accessKey.isEmpty || existingBucket.isEmpty || endpoint.isEmpty || region.isEmpty || displayName.isEmpty
		}.eraseToAnyPublisher()

	let verifier: S3CredentialVerifierType
	let credentialManager: S3CredentialManagerType
	let credentialIdentifier: String
	private let cloudProviderUpdating: CloudProviderUpdating

	init(displayName: String = "", credential: S3Credential? = nil, verifier: S3CredentialVerifierType = S3CredentialVerifier.shared, credentialManager: S3CredentialManagerType = S3CredentialManager.shared, cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared) {
		self.verifier = verifier
		self.credentialManager = credentialManager
		self.cloudProviderUpdating = cloudProviderUpdating
		self.displayName = displayName
		if let credential = credential {
			self.secretKey = credential.secretKey
			self.accessKey = credential.accessKey
			self.existingBucket = credential.bucket
			self.endpoint = credential.url.absoluteString
			self.region = credential.region
			self.credentialIdentifier = credential.identifier
		} else {
			self.credentialIdentifier = UUID().uuidString
		}
	}

	func saveS3Credential() {
		guard !secretKey.isEmpty, !accessKey.isEmpty, !existingBucket.isEmpty, !endpoint.isEmpty, !region.isEmpty, !displayName.isEmpty else {
			loginState = .error(S3AuthenticationError.emptyField)
			return
		}
		guard let url = URL(string: endpoint),
		      let scheme = url.scheme?.lowercased(),
		      scheme == "http" || scheme == "https",
		      url.host != nil else {
			loginState = .error(S3AuthenticationError.invalidEndpoint)
			return
		}
		let credential = S3Credential(accessKey: accessKey,
		                              secretKey: secretKey,
		                              url: url,
		                              bucket: existingBucket,
		                              region: region,
		                              identifier: credentialIdentifier)
		loginState = .verifyingCredentials
		Task {
			do {
				let verifiedCredential = try await verifier.verifyCredential(credential)
				try credentialManager.save(credential: verifiedCredential, displayName: displayName)
				cloudProviderUpdating.providerShouldUpdate(with: verifiedCredential.identifier)
				loginState = .loggedIn(verifiedCredential)
			} catch {
				handleError(error)
			}
		}
	}

	private func handleError(_ error: Error) {
		let convertedError = error.isUnauthorizedError ? S3AuthenticationError.invalidCredentials : error
		loginState = .error(convertedError)
	}
}

enum S3LoginState {
	case error(Error)
	case verifyingCredentials
	case loggedIn(S3Credential)
	case notLoggedIn
}

enum S3AuthenticationError: Error {
	case emptyField
	case invalidEndpoint
	case invalidCredentials
}

extension S3AuthenticationError: LocalizedError {
	var errorDescription: String? {
		switch self {
		case .emptyField:
			return nil
		case .invalidEndpoint:
			return LocalizedString.getValue("s3Authentication.error.invalidEndpoint")
		case .invalidCredentials:
			return LocalizedString.getValue("s3Authentication.error.invalidCredentials")
		}
	}
}
