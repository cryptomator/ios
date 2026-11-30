//
//  SalePromo.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 17.03.25.
//  Copyright © 2025 Skymatic GmbH. All rights reserved.
//

import Dependencies
import Foundation

public struct SalePromo: Sendable {
	@Dependency(\.cryptomatorSettings) private var cryptomatorSettings

	public static let shared = SalePromo()
	public static let december2026Emoji = "🎄"
	public static let december2026Discount = "50%* off until December 31"

	public static func isDecember2026Active() -> Bool {
		let saleStartComponents = DateComponents(year: 2026, month: 12, day: 1)
		let saleEndComponents = DateComponents(year: 2027, month: 1, day: 1)
		let gregorian = Calendar(identifier: .gregorian)
		guard let saleStartDate = gregorian.date(from: saleStartComponents), let saleEndDate = gregorian.date(from: saleEndComponents) else {
			return false
		}
		let now = Date()
		return now >= saleStartDate && now < saleEndDate
	}

	public func shouldShowDecember2026Banner() -> Bool {
		#if !ALWAYS_PREMIUM
		return SalePromo.isDecember2026Active()
			&& !(cryptomatorSettings.fullVersionUnlocked || cryptomatorSettings.hasRunningSubscription)
			&& !cryptomatorSettings.december2026BannerDismissed
		#else
		return false
		#endif
	}

	public func shouldShowDecember2026UnlockPromo() -> Bool {
		#if !ALWAYS_PREMIUM
		return SalePromo.isDecember2026Active()
			&& !(cryptomatorSettings.fullVersionUnlocked || cryptomatorSettings.hasRunningSubscription)
			&& !cryptomatorSettings.december2026UnlockPromoShown
		#else
		return false
		#endif
	}
}
