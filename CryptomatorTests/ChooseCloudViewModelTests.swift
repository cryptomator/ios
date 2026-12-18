//
//  ChooseCloudViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest
@testable import Cryptomator

@MainActor
class ChooseCloudViewModelTests: XCTestCase {
	private let builtInClouds: [CloudProviderType] = [.localFileSystem(type: .iCloudDrive), .dropbox, .webDAV(type: .custom), .s3(type: .custom)]
	private let question = "Where?"
	private let webDAVPresets = WebDAVType.presets.map { CloudProviderType.webDAV(type: $0) }
	private let s3Presets = S3Type.presets.map { CloudProviderType.s3(type: $0) }

	func testNoAccountsInPicker() {
		let viewModel = ChooseCloudViewModel(builtInClouds: builtInClouds, questionHeader: question, hasAccounts: { _ in false })

		XCTAssertEqual([
			ChooseCloudViewModel.Section(title: question, clouds: builtInClouds),
			ChooseCloudViewModel.Section(title: LocalizedString.getValue("chooseCloud.section.webDAVServices"), clouds: webDAVPresets),
			ChooseCloudViewModel.Section(title: LocalizedString.getValue("chooseCloud.section.s3Services"), clouds: s3Presets)
		], viewModel.sections)
	}

	func testNoAccountsInSettings() {
		let viewModel = ChooseCloudViewModel(builtInClouds: builtInClouds, questionHeader: nil, hasAccounts: { _ in false })

		XCTAssertEqual([nil, LocalizedString.getValue("chooseCloud.section.webDAVServices"), LocalizedString.getValue("chooseCloud.section.s3Services")], viewModel.sections.map(\.title))
		XCTAssertEqual(builtInClouds, viewModel.sections.first?.clouds)
	}

	func testMixedAccountsInPicker() {
		let setUpClouds: Set<CloudProviderType> = [.webDAV(type: .nextcloud), .s3(type: .custom), .s3(type: .wasabi), .localFileSystem(type: .iCloudDrive)]
		let viewModel = ChooseCloudViewModel(builtInClouds: builtInClouds, questionHeader: question, hasAccounts: { setUpClouds.contains($0) })

		XCTAssertEqual([
			ChooseCloudViewModel.Section(title: question, clouds: [.localFileSystem(type: .iCloudDrive), .s3(type: .custom), .webDAV(type: .nextcloud), .s3(type: .wasabi)]),
			ChooseCloudViewModel.Section(title: LocalizedString.getValue("chooseCloud.section.moreCloudServices"), clouds: [.dropbox, .webDAV(type: .custom)]),
			ChooseCloudViewModel.Section(title: LocalizedString.getValue("chooseCloud.section.webDAVServices"), clouds: webDAVPresets.filter { $0 != .webDAV(type: .nextcloud) }),
			ChooseCloudViewModel.Section(title: LocalizedString.getValue("chooseCloud.section.s3Services"), clouds: s3Presets.filter { $0 != .s3(type: .wasabi) })
		], viewModel.sections)
	}

	func testMixedAccountsInSettings() {
		let viewModel = ChooseCloudViewModel(builtInClouds: builtInClouds, questionHeader: nil, hasAccounts: { $0 == .dropbox })

		XCTAssertEqual([LocalizedString.getValue("chooseCloud.section.yourServices"), LocalizedString.getValue("chooseCloud.section.moreCloudServices"), LocalizedString.getValue("chooseCloud.section.webDAVServices"), LocalizedString.getValue("chooseCloud.section.s3Services")], viewModel.sections.map(\.title))
		XCTAssertEqual([.dropbox], viewModel.sections.first?.clouds)
	}

	func testFailingAccountCheckCountsAsNoAccountsForThatServiceOnly() {
		let viewModel = ChooseCloudViewModel(builtInClouds: builtInClouds, questionHeader: nil, hasAccounts: { cloudProviderType in
			if cloudProviderType == .dropbox {
				throw MockError.notMocked
			}
			return cloudProviderType == .s3(type: .custom)
		})

		XCTAssertEqual([.s3(type: .custom)], viewModel.sections.first?.clouds)
		XCTAssertEqual([.localFileSystem(type: .iCloudDrive), .dropbox, .webDAV(type: .custom)], viewModel.sections[1].clouds)
	}

	func testReloadMovesNewlySetUpService() {
		var setUpClouds = Set<CloudProviderType>()
		let viewModel = ChooseCloudViewModel(builtInClouds: builtInClouds, questionHeader: nil, hasAccounts: { setUpClouds.contains($0) })
		XCTAssertNil(viewModel.sections.first?.title)

		for newlySetUpCloud in [CloudProviderType.webDAV(type: .koofr), .s3(type: .hetzner)] {
			setUpClouds = [newlySetUpCloud]
			viewModel.reload()

			XCTAssertEqual([newlySetUpCloud], viewModel.sections.first?.clouds, "\(newlySetUpCloud)")
			XCTAssertEqual(1, viewModel.sections.flatMap(\.clouds).filter { $0 == newlySetUpCloud }.count, "\(newlySetUpCloud)")
		}
	}
}
