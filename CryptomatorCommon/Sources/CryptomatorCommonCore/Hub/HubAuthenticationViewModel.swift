import AppAuthCore
import CocoaLumberjackSwift
import CryptoKit
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Dependencies
import Foundation
import JOSESwift
import UIKit

public enum HubAuthenticationViewModelError: LocalizedError {
	case missingHubConfig
	case missingAuthState

	public var errorDescription: String? {
		switch self {
		case .missingHubConfig:
			return LocalizedString.getValue("hubAuthentication.error.incompleteHubConfig")
		case .missingAuthState:
			return nil
		}
	}
}

public protocol HubAuthenticationViewModelDelegate: AnyObject {
	@MainActor
	func hubAuthenticationViewModelWantsToShowLoadingIndicator()

	@MainActor
	func hubAuthenticationViewModelWantsToHideLoadingIndicator() async

	@MainActor
	func hubAuthenticationViewModelWantsToShowNeedsAccountInitAlert(profileURL: URL)
}

@MainActor
public final class HubAuthenticationViewModel: ObservableObject {
	public enum State: Equatable {
		case accessNotGranted
		case licenseExceeded
		case deviceRegistration(DeviceRegistration)
		case error(description: String)
		case vaultArchived
	}

	public enum DeviceRegistration: Equatable {
		case deviceName
		case needsAuthorization
	}

	@Published var authenticationFlowState: State?
	@Published public var deviceName: String = UIDevice.current.name
	@Published public var setupCode: String = ""
	private(set) var isLoggedIn = false

	private let vaultConfig: UnverifiedVaultConfig
	private let authState: OIDAuthState
	private let unlockHandler: HubVaultUnlockHandler
	@Dependency(\.hubDeviceRegisteringService) var deviceRegisteringService
	@Dependency(\.hubKeyService) var hubKeyService
	@Dependency(\.cryptomatorHubKeyProvider) var cryptomatorHubKeyProvider
	@Dependency(\.hubLicenseVerifier) var hubLicenseVerifier
	private weak var delegate: HubAuthenticationViewModelDelegate?

	public init(authState: OIDAuthState,
	            vaultConfig: UnverifiedVaultConfig,
	            unlockHandler: HubVaultUnlockHandler,
	            delegate: HubAuthenticationViewModelDelegate) {
		self.authState = authState
		self.vaultConfig = vaultConfig
		self.unlockHandler = unlockHandler
		self.delegate = delegate
	}

	public func register() async {
		guard let hubConfig = vaultConfig.allegedHubConfig else {
			await setStateToErrorState(with: HubAuthenticationViewModelError.missingHubConfig)
			return
		}

		do {
			try await deviceRegisteringService.registerDevice(withName: deviceName, hubConfig: hubConfig, authState: authState, setupCode: setupCode)
		} catch {
			await setStateToErrorState(with: error)
			return
		}
		authenticationFlowState = .deviceRegistration(.needsAuthorization)
	}

	public func refresh() async {
		await continueToAccessCheck()
	}

	public func continueToAccessCheck() async {
		delegate?.hubAuthenticationViewModelWantsToShowLoadingIndicator()

		let authFlow: HubAuthenticationFlow
		do {
			authFlow = try await hubKeyService.receiveKey(authState: authState, vaultConfig: vaultConfig)
		} catch {
			await setStateToErrorState(with: error)
			return
		}
		await delegate?.hubAuthenticationViewModelWantsToHideLoadingIndicator()

		switch authFlow {
		case let .success(response):
			await receivedExistingKey(response)
		case .accessNotGranted:
			authenticationFlowState = .accessNotGranted
		case .needsDeviceRegistration:
			authenticationFlowState = .deviceRegistration(.deviceName)
		case .licenseExceeded:
			authenticationFlowState = .licenseExceeded
		case let .requiresAccountInitialization(profileURL):
			delegate?.hubAuthenticationViewModelWantsToShowNeedsAccountInitAlert(profileURL: profileURL)
		case .vaultArchived:
			authenticationFlowState = .vaultArchived
		}
	}

	private func receivedExistingKey(_ flowResponse: HubAuthenticationFlowSuccess) async {
		let subscriptionState: HubSubscriptionState
		let userKey: P384.KeyAgreement.PrivateKey
		do {
			let deviceKey = try cryptomatorHubKeyProvider.getPrivateKey()
			userKey = try JWEHelper.decryptUserKey(jwe: flowResponse.encryptedUserKey, privateKey: deviceKey)
			subscriptionState = resolveSubscriptionState(iosLicenseToken: flowResponse.iosLicenseToken,
			                                             legacySubscriptionState: flowResponse.legacySubscriptionState)
		} catch {
			await setStateToErrorState(with: error)
			return
		}

		let response = HubUnlockResponse(jwe: flowResponse.encryptedVaultKey,
		                                 privateKey: userKey,
		                                 subscriptionState: subscriptionState)
		isLoggedIn = true
		await unlockHandler.didSuccessfullyRemoteUnlock(response)
	}

	private func setStateToErrorState(with error: Error) async {
		await delegate?.hubAuthenticationViewModelWantsToHideLoadingIndicator()
		authenticationFlowState = .error(description: error.localizedDescription)
	}

	private func resolveSubscriptionState(iosLicenseToken: String?, legacySubscriptionState: String?) -> HubSubscriptionState {
		guard let licenseToken = iosLicenseToken, !licenseToken.isEmpty else {
			return getLegacySubscriptionState(from: legacySubscriptionState)
		}
		do {
			switch try hubLicenseVerifier.verify(token: licenseToken) {
			case .valid:
				return .active
			case .expired:
				DDLogInfo("Hub-iOS-License expired, defaulting to inactive")
				return .inactive
			}
		} catch {
			DDLogError("Hub-iOS-License verification failed: \(error), defaulting to inactive")
			return .inactive
		}
	}

	private func getLegacySubscriptionState(from legacySubscriptionState: String?) -> HubSubscriptionState {
		guard let subscriptionStateValue = legacySubscriptionState else {
			DDLogInfo("Hub-Subscription-State header missing, defaulting to inactive")
			return .inactive
		}
		switch subscriptionStateValue {
		case "ACTIVE":
			return .active
		case "INACTIVE":
			return .inactive
		default:
			DDLogInfo("Unknown Hub-Subscription-State value: \(subscriptionStateValue), defaulting to inactive")
			return .inactive
		}
	}
}
