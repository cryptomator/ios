//
//  CryptomatorUserDefaults.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 22.09.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Dependencies
import Foundation

public protocol CryptomatorSettings: Sendable {
	var debugModeEnabled: Bool { get set }
	var trialExpirationDate: Date? { get set }
	var fullVersionUnlocked: Bool { get set }
	var hasRunningSubscription: Bool { get set }
	var lastLifetimePurchaseDate: Date? { get set }
	var subscriptionEndedSince: Date? { get set }
	var trustedHubAuthorities: Set<String> { get set }
	#if !ALWAYS_PREMIUM
	var december2026BannerDismissed: Bool {
		get set
	}

	var december2026UnlockPromoShown: Bool {
		get set
	}
	#endif
}

private enum CryptomatorSettingsKey: DependencyKey {
	#if DEBUG
	static let testValue: CryptomatorSettings = CryptomatorSettingsMock()
	#endif
	static let liveValue: CryptomatorSettings = CryptomatorUserDefaults.shared
}

public extension DependencyValues {
	var cryptomatorSettings: CryptomatorSettings {
		get { self[CryptomatorSettingsKey.self] }
		set { self[CryptomatorSettingsKey.self] = newValue }
	}
}

/// @unchecked Sendable: `UserDefaults` is documented as thread-safe
public final class CryptomatorUserDefaults: @unchecked Sendable {
	public static let shared = CryptomatorUserDefaults()

	public static let isTestFlightEnvironment = detectTestFlightEnvironment()
	private let defaults = UserDefaults(suiteName: CryptomatorConstants.appGroupName)!

	#if DEBUG
	private static let debugModeEnabledDefaultValue = true
	#else
	private static let debugModeEnabledDefaultValue = false
	#endif

	/**
	  Detects an TestFlight release by checking the last path component of the App Store receipt URL

	  For a normal App Store release the `appStoreReceiptURL` ends with `/receipt` and for a TestFlight release the `appStoreReceiptURL` ends with `/sandboxReceipt`.
	 */
	private static func detectTestFlightEnvironment() -> Bool {
		return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
	}

	private func read<T>(property: String = #function) -> T? {
		return defaults.object(forKey: key(from: property)) as? T
	}

	private func write<T>(value: T, to property: String = #function) {
		defaults.set(value, forKey: key(from: property))
		DDLogDebug("Setting \(property) was written with value \(value)")
	}

	/// Logs only the number of values, because they can be server addresses.
	private func write(value: [String], to property: String = #function) {
		defaults.set(value, forKey: key(from: property))
		DDLogDebug("Setting \(property) was written with \(value.count) values")
	}

	private func write<T>(value: T?, to property: String = #function) {
		if let value = value {
			write(value: value, to: property)
		} else {
			defaults.removeObject(forKey: key(from: property))
			DDLogDebug("Setting \(property) was removed")
		}
	}

	private func key(from property: String) -> String {
		if CryptomatorUserDefaults.isTestFlightEnvironment {
			return "\(property)-TestFlight"
		}
		return property
	}
}

extension CryptomatorUserDefaults: CryptomatorSettings {
	public var showOnboardingAtStartup: Bool {
		get { read() ?? true }
		set { write(value: newValue) }
	}

	public var showedTrialExpiredAtStartup: Bool {
		get { read() ?? false }
		set { write(value: newValue) }
	}

	public var fullVersionUnlocked: Bool {
		get { read() ?? false }
		set { write(value: newValue) }
	}

	public var trialExpirationDate: Date? {
		get { read() }
		set { write(value: newValue) }
	}

	public var debugModeEnabled: Bool {
		get { read() ?? CryptomatorUserDefaults.debugModeEnabledDefaultValue }
		set { write(value: newValue) }
	}

	public var hasRunningSubscription: Bool {
		get { read() ?? false }
		set { write(value: newValue) }
	}

	public var lastLifetimePurchaseDate: Date? {
		get { read() }
		set { write(value: newValue) }
	}

	public var subscriptionEndedSince: Date? {
		get { read() }
		set { write(value: newValue) }
	}

	public var trustedHubAuthorities: Set<String> {
		get { Set(read() as [String]? ?? []) }
		set { write(value: Array(newValue).sorted()) }
	}

	#if !ALWAYS_PREMIUM
	public var december2026BannerDismissed: Bool {
		get { read() ?? false }
		set { write(value: newValue) }
	}

	public var december2026UnlockPromoShown: Bool {
		get { read() ?? false }
		set { write(value: newValue) }
	}
	#endif
}
