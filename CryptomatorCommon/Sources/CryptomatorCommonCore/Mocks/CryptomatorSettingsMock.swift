//
//  CryptomatorSettingsMock.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 23.11.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import Foundation

/// @unchecked Sendable: test double, never touched concurrently
class CryptomatorSettingsMock: CryptomatorSettings, @unchecked Sendable {
	var trialExpirationDate: Date?
	var debugModeEnabled: Bool = false
	var fullVersionUnlocked: Bool = false
	var hasRunningSubscription: Bool = false
	var lastLifetimePurchaseDate: Date?
	var subscriptionEndedSince: Date?
	var trustedHubAuthorities: Set<String> = []
	#if !ALWAYS_PREMIUM
	var december2026BannerDismissed: Bool = false
	var december2026UnlockPromoShown: Bool = false
	#endif
}
#endif
