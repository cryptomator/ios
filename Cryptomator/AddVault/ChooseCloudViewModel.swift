//
//  ChooseCloudViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 25.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore

class ChooseCloudViewModel {
	struct Section: Equatable {
		let title: String?
		let clouds: [CloudProviderType]
	}

	static let builtInClouds: [CloudProviderType] = [.localFileSystem(type: .iCloudDrive), .dropbox, .googleDrive, .microsoftGraph(type: .oneDrive), .microsoftGraph(type: .sharePoint), .pCloud, .box, .webDAV(type: .custom), .s3(type: .custom), .smb, .sftp, .localFileSystem(type: .custom)]

	private(set) var sections = [Section]()
	private let builtInClouds: [CloudProviderType]
	private let questionHeader: String?
	private let hasAccounts: (CloudProviderType) throws -> Bool

	init(builtInClouds: [CloudProviderType], questionHeader: String?, hasAccounts: @escaping (CloudProviderType) throws -> Bool = { try DatabaseManager.shared.hasAccounts(for: $0) }) {
		self.builtInClouds = builtInClouds
		self.questionHeader = questionHeader
		self.hasAccounts = hasAccounts
		reload()
	}

	func reload() {
		let webDAVPresets = WebDAVType.presets.map { CloudProviderType.webDAV(type: $0) }
		let s3Presets = S3Type.presets.map { CloudProviderType.s3(type: $0) }
		let allClouds = builtInClouds + webDAVPresets + s3Presets
		let yourClouds = allClouds.filter(isSetUp)
		let setUpClouds = Set(yourClouds)
		let builtInTitle = yourClouds.isEmpty ? questionHeader : LocalizedString.getValue("chooseCloud.section.moreCloudServices")
		sections = [
			Section(title: questionHeader ?? LocalizedString.getValue("chooseCloud.section.yourServices"), clouds: yourClouds),
			Section(title: builtInTitle, clouds: builtInClouds.filter { !setUpClouds.contains($0) }),
			Section(title: LocalizedString.getValue("chooseCloud.section.webDAVServices"), clouds: webDAVPresets.filter { !setUpClouds.contains($0) }),
			Section(title: LocalizedString.getValue("chooseCloud.section.s3Services"), clouds: s3Presets.filter { !setUpClouds.contains($0) })
		].filter { !$0.clouds.isEmpty }
	}

	private func isSetUp(_ cloudProviderType: CloudProviderType) -> Bool {
		do {
			return try hasAccounts(cloudProviderType)
		} catch {
			DDLogError("Checking the accounts of \(cloudProviderType) failed with error: \(error)")
			return false
		}
	}
}
