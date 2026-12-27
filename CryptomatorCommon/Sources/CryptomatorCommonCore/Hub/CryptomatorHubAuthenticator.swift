//
//  CryptomatorHubAuthenticator.swift
//	CryptomatorCommonCore
//
//  Created by Philipp Schmid on 22.07.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import AppAuthCore
import CryptoKit
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Dependencies
import Foundation
import JOSESwift

public enum HubAuthenticationFlow {
	case success(HubAuthenticationFlowSuccess)
	case accessNotGranted
	case needsDeviceRegistration
	case licenseExceeded
	case requiresAccountInitialization(at: URL)
	case vaultArchived
}

public struct HubAuthenticationFlowSuccess {
	public let encryptedUserKey: JWE
	public let encryptedVaultKey: JWE
	public let iosLicenseToken: String?
	public let legacySubscriptionState: String?
}

public enum CryptomatorHubAuthenticatorError: LocalizedError {
	case unexpectedError
	case unexpectedResponse
	case deviceNameAlreadyExists

	case invalidVaultConfig
	case invalidHubConfig
	case invalidBaseURL
	case invalidDeviceResourceURL
	case missingAccessToken
	case incompatibleHubVersion

	public var errorDescription: String? {
		switch self {
		case .invalidVaultConfig, .invalidHubConfig, .invalidBaseURL:
			return LocalizedString.getValue("hubAuthentication.error.incompleteHubConfig")
		case .unexpectedError, .unexpectedResponse, .deviceNameAlreadyExists, .invalidDeviceResourceURL, .missingAccessToken, .incompatibleHubVersion:
			return nil
		}
	}
}

public final class CryptomatorHubAuthenticator: HubDeviceRegistering, HubKeyReceiving {
	typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

	private static let scheme = "hub+"
	private static let minimumHubVersion = 2
	private static let iosLicenseHeader = "Hub-iOS-License"
	private static let legacySubscriptionStateHeader = "Hub-Subscription-State"
	private let cryptomatorHubKeyProviderDependency = Dependency(\.cryptomatorHubKeyProvider)
	private var cryptomatorHubKeyProvider: CryptomatorHubKeyProvider {
		cryptomatorHubKeyProviderDependency.wrappedValue
	}

	private let load: DataLoader

	public init() {
		self.load = { try await URLSession.shared.data(for: $0) }
	}

	init(load: @escaping DataLoader) {
		self.load = load
	}

	// swiftlint:disable:next cyclomatic_complexity
	public func receiveKey(authState: OIDAuthState, vaultConfig: UnverifiedVaultConfig) async throws -> HubAuthenticationFlow {
		guard let hubConfig = vaultConfig.allegedHubConfig, let vaultBaseURL = getVaultBaseURL(from: vaultConfig) else {
			throw CryptomatorHubAuthenticatorError.invalidVaultConfig
		}

		guard let apiBaseURL = hubConfig.getAPIBaseURL(), let webAppURL = hubConfig.getWebAppURL() else {
			throw CryptomatorHubAuthenticatorError.invalidHubConfig
		}

		guard try await hubInstanceHasMinimumAPILevel(of: Self.minimumHubVersion, apiBaseURL: apiBaseURL, authState: authState) else {
			throw CryptomatorHubAuthenticatorError.incompatibleHubVersion
		}

		let retrieveMasterkeyResponse = try await getVaultMasterKey(vaultBaseURL: vaultBaseURL,
		                                                            authState: authState,
		                                                            webAppURL: webAppURL)

		let encryptedVaultKey: String
		let iosLicenseToken: String?
		let legacySubscriptionState: String?
		switch retrieveMasterkeyResponse {
		case let .success(key, licenseToken, subscriptionState):
			encryptedVaultKey = key
			iosLicenseToken = licenseToken
			legacySubscriptionState = subscriptionState
		case .accessNotGranted:
			return .accessNotGranted
		case .licenseExceeded:
			return .licenseExceeded
		case let .requiresAccountInitialization(profileURL):
			return .requiresAccountInitialization(at: profileURL)
		case .legacyHubVersion:
			throw CryptomatorHubAuthenticatorError.incompatibleHubVersion
		case .vaultArchived:
			return .vaultArchived
		}

		let retrieveUserPrivateKeyResponse = try await getUserKey(apiBaseURL: apiBaseURL, authState: authState)

		let encryptedUserKey: String
		switch retrieveUserPrivateKeyResponse {
		case let .unlockedSucceeded(deviceDto):
			encryptedUserKey = deviceDto.userPrivateKey
		case .deviceSetup:
			return .needsDeviceRegistration
		}

		let encryptedUserKeyJWE = try JWE(compactSerialization: encryptedUserKey)
		let encryptedVaultKeyJWE = try JWE(compactSerialization: encryptedVaultKey)

		return .success(.init(encryptedUserKey: encryptedUserKeyJWE,
		                      encryptedVaultKey: encryptedVaultKeyJWE,
		                      iosLicenseToken: iosLicenseToken,
		                      legacySubscriptionState: legacySubscriptionState))
	}

	/**
	 Registers a new device.

	 Registers a new mobile device at the Hub instance derived from the `hubConfig` with the given `name`.

	 The device registration consists of two requests:

	 1. Request the encrypted user key which can be decrypted by using the `setupCode`.
	 2. Send a Create Device request to the Hub instance which contains the user key encrypted with the device key pair.
	 */
	public func registerDevice(withName name: String,
	                           hubConfig: HubConfig,
	                           authState: OIDAuthState,
	                           setupCode: String) async throws {
		guard let apiBaseURL = hubConfig.getAPIBaseURL() else {
			throw CryptomatorHubAuthenticatorError.invalidBaseURL
		}

		let userDto = try await getUser(apiBaseURL: apiBaseURL, authState: authState)

		let publicKey = try cryptomatorHubKeyProvider.getPublicKey()

		let encryptedUserKeyJWE = try getEncryptedUserKeyJWE(userDto: userDto, setupCode: setupCode, publicKey: publicKey)

		let deviceID = try getDeviceID()
		let derPubKey = publicKey.derRepresentation

		let now = ISO8601DateFormatter().string(from: Date())

		let dto = CreateDeviceDto(id: deviceID,
		                          name: name,
		                          type: "MOBILE",
		                          publicKey: derPubKey.base64EncodedString(),
		                          userPrivateKey: encryptedUserKeyJWE.compactSerializedString,
		                          creationTime: now)

		try await createDevice(dto, apiBaseURL: apiBaseURL, authState: authState)
	}

	private func getUser(apiBaseURL: URL, authState: OIDAuthState) async throws -> UserDto {
		let url = apiBaseURL.appendingPathComponent("users/me")
		let (accessToken, _) = try await authState.performAction()
		guard let accessToken = accessToken else {
			throw CryptomatorHubAuthenticatorError.missingAccessToken
		}
		var request = URLRequest(url: url)
		request.allHTTPHeaderFields = ["Authorization": "Bearer \(accessToken)"]
		let (data, response) = try await load(request)
		let httpResponse = response as? HTTPURLResponse
		guard httpResponse?.statusCode == 200 else {
			throw CryptomatorHubAuthenticatorError.unexpectedResponse
		}
		return try JSONDecoder().decode(UserDto.self, from: data)
	}

	private func getEncryptedUserKeyJWE(userDto: UserDto, setupCode: String, publicKey: P384.KeyAgreement.PublicKey) throws -> JWE {
		let privateKey = Data(userDto.privateKey.utf8)
		let jwe = try JWE(compactSerialization: privateKey)
		let userKey = try JWEHelper.decryptUserKey(jwe: jwe, setupCode: setupCode)
		return try JWEHelper.encryptUserKey(userKey: userKey, deviceKey: publicKey)
	}

	private func createDevice(_ dto: CreateDeviceDto, apiBaseURL: URL, authState: OIDAuthState) async throws {
		let deviceResourceURL = apiBaseURL.appendingPathComponent("devices")
		let deviceURL = deviceResourceURL.appendingPathComponent(dto.id)

		var request = URLRequest(url: deviceURL)
		request.httpMethod = "PUT"
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.httpBody = try JSONEncoder().encode(dto)

		let (accessToken, _) = try await authState.performAction()
		guard let secondAccessToken = accessToken else {
			throw CryptomatorHubAuthenticatorError.missingAccessToken
		}
		request.allHTTPHeaderFields = ["Authorization": "Bearer \(secondAccessToken)"]

		let (_, response) = try await load(request)

		switch (response as? HTTPURLResponse)?.statusCode {
		case 201:
			break
		case 409:
			throw CryptomatorHubAuthenticatorError.deviceNameAlreadyExists
		default:
			throw CryptomatorHubAuthenticatorError.unexpectedResponse
		}
	}

	private func getVaultBaseURL(from vaultConfig: UnverifiedVaultConfig) -> URL? {
		guard let keyId = vaultConfig.keyId, keyId.hasPrefix(CryptomatorHubAuthenticator.scheme) else {
			return nil
		}
		let baseURLPath = keyId.deletingPrefix(CryptomatorHubAuthenticator.scheme)
		return URL(string: baseURLPath)
	}

	private func getDeviceID() throws -> String {
		let publicKey = try cryptomatorHubKeyProvider.getPublicKey()
		let digest = SHA256.hash(data: publicKey.derRepresentation)
		// Must stay uppercase hex, the format Hub has registered existing devices under.
		return digest.map { String(format: "%02X", $0) }.joined()
	}

	/**
	 Checks if the Hub instance at `apiBaseURL` has at least the API level of `minimumLevel`.

	 - Note: The legacy Hub which is not supported returns a 0.
	 */
	private func hubInstanceHasMinimumAPILevel(of minimumLevel: Int, apiBaseURL: URL, authState: OIDAuthState) async throws -> Bool {
		let url = apiBaseURL.appendingPathComponent("config")
		let (accessToken, _) = try await authState.performAction()
		guard let accessToken = accessToken else {
			throw CryptomatorHubAuthenticatorError.missingAccessToken
		}
		var request = URLRequest(url: url)
		request.allHTTPHeaderFields = ["Authorization": "Bearer \(accessToken)"]
		let (data, response) = try await load(request)

		guard (response as? HTTPURLResponse)?.statusCode == 200 else {
			throw CryptomatorHubAuthenticatorError.unexpectedResponse
		}
		let config = try JSONDecoder().decode(APIConfigDto.self, from: data)
		return config.apiLevel >= minimumLevel
	}

	private func getVaultMasterKey(vaultBaseURL: URL, authState: OIDAuthState, webAppURL: URL) async throws -> RetrieveVaultMasterkeyEncryptedForUserResponse {
		let url = vaultBaseURL.appendingPathComponent("access-token")
		let (accessToken, _) = try await authState.performAction()
		guard let accessToken = accessToken else {
			throw CryptomatorHubAuthenticatorError.missingAccessToken
		}
		var urlRequest = URLRequest(url: url)
		let deviceID = try getDeviceID()
		urlRequest.allHTTPHeaderFields = ["Authorization": "Bearer \(accessToken)", "Hub-Device-ID": deviceID]
		let (data, response) = try await load(urlRequest)
		let httpResponse = response as? HTTPURLResponse
		switch httpResponse?.statusCode {
		case 200:
			guard let body = String(data: data, encoding: .utf8) else {
				throw CryptomatorHubAuthenticatorError.unexpectedResponse
			}
			return .success(encryptedVaultKey: body,
			                iosLicenseToken: httpResponse?.value(forHTTPHeaderField: CryptomatorHubAuthenticator.iosLicenseHeader),
			                legacySubscriptionState: httpResponse?.value(forHTTPHeaderField: CryptomatorHubAuthenticator.legacySubscriptionStateHeader))
		case 402:
			return .licenseExceeded
		case 403:
			return .accessNotGranted
		case 410:
			return .vaultArchived
		case 404:
			return .legacyHubVersion
		case 449:
			let profileURL = webAppURL.appendingPathComponent("profile")
			return .requiresAccountInitialization(at: profileURL)
		default:
			throw CryptomatorHubAuthenticatorError.unexpectedResponse
		}
	}

	private func getUserKey(apiBaseURL: URL, authState: OIDAuthState) async throws -> RetrieveUserEncryptedPKResponse {
		let deviceID = try getDeviceID()
		let url = apiBaseURL.appendingPathComponent("devices").appendingPathComponent(deviceID)
		let (accessToken, _) = try await authState.performAction()
		guard let accessToken = accessToken else {
			throw CryptomatorHubAuthenticatorError.missingAccessToken
		}
		var urlRequest = URLRequest(url: url)
		urlRequest.allHTTPHeaderFields = ["Authorization": "Bearer \(accessToken)"]
		let (data, response) = try await load(urlRequest)
		let httpResponse = response as? HTTPURLResponse

		switch httpResponse?.statusCode {
		case 200:
			return try .unlockedSucceeded(JSONDecoder().decode(DeviceDto.self, from: data))
		case 404:
			return .deviceSetup
		default:
			throw CryptomatorHubAuthenticatorError.unexpectedResponse
		}
	}

	struct CreateDeviceDto: Codable {
		let id: String
		let name: String
		let type: String
		let publicKey: String
		let userPrivateKey: String
		let creationTime: String
	}

	private struct APIConfigDto: Codable {
		let apiLevel: Int
	}

	private enum RetrieveUserEncryptedPKResponse {
		/// 200
		case unlockedSucceeded(DeviceDto)
		/// 404
		case deviceSetup
	}

	private enum RetrieveVaultMasterkeyEncryptedForUserResponse {
		/// 200
		case success(encryptedVaultKey: String, iosLicenseToken: String?, legacySubscriptionState: String?)
		/// 403
		case accessNotGranted
		/// 402
		case licenseExceeded
		/// 449
		case requiresAccountInitialization(at: URL)
		/// 404
		case legacyHubVersion
		/// 410
		case vaultArchived
	}

	private struct DeviceDto: Codable {
		let userPrivateKey: String
	}
}

extension OIDAuthState {
	func performAction() async throws -> (String?, String?) {
		try await withCheckedThrowingContinuation({ continuation in
			performAction { accessToken, idToken, error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume(returning: (accessToken, idToken))
				}
			}
		})
	}
}

extension String {
	func deletingPrefix(_ prefix: String) -> String {
		guard hasPrefix(prefix) else { return self }
		return String(dropFirst(prefix.count))
	}
}

public extension HubConfig {
	func getAPIBaseURL() -> URL? {
		if let apiBaseUrl {
			return URL(string: apiBaseUrl)
		}
		guard let devicesResourceUrl, let deviceResourceURL = URL(string: devicesResourceUrl) else {
			return nil
		}
		return deviceResourceURL.deletingLastPathComponent()
	}

	func getWebAppURL() -> URL? {
		getAPIBaseURL()?.deletingLastPathComponent().appendingPathComponent("app")
	}
}

private struct UserDto: Codable {
	let id: String
	let name: String
	let publicKey: String
	let privateKey: String
	let setupCode: String
}
