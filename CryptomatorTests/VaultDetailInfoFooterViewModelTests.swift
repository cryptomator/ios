//
//  VaultDetailInfoFooterViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest
@testable import Cryptomator

@MainActor
class VaultDetailInfoFooterViewModelTests: XCTestCase {
	func testLoginNamesDropboxTeam() async throws {
		let footer = createFooter(cached: OAuthLoginInfo(username: "alice@example.com", teamName: "Cached Team"), fetched: OAuthLoginInfo(username: "alice@example.com", teamName: "Fetched Team"))

		XCTAssert(footer.attributedText.value.string.hasPrefix(loggedInText(for: "alice@example.com (Cached Team)")))
		try await waitUntil { footer.attributedText.value.string.hasPrefix(loggedInText(for: "alice@example.com (Fetched Team)")) }
	}

	func testLoginWithoutTeamShowsOnlyEmail() async throws {
		let footer = createFooter(cached: OAuthLoginInfo(username: "cached@example.com"), fetched: OAuthLoginInfo(username: "fetched@example.com"))

		XCTAssert(footer.attributedText.value.string.hasPrefix(loggedInText(for: "cached@example.com")))
		try await waitUntil { footer.attributedText.value.string.hasPrefix(loggedInText(for: "fetched@example.com")) }
	}

	private func loggedInText(for accountName: String) -> String {
		return String(format: LocalizedString.getValue("vaultDetail.info.footer.accountInfo"), accountName, CloudProviderType.dropbox.localizedString()) + " "
	}

	private func createFooter(cached: OAuthLoginInfo, fetched: OAuthLoginInfo) -> VaultDetailInfoFooterViewModel {
		return VaultDetailInfoFooterViewModel(vault: createDropboxVault(), credentialMissing: false, cachedLoginInfo: { _, _ in cached }, fetchLoginInfo: { _, _ in fetched })
	}
}
