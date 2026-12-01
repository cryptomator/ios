//
//  SaveFileIntentHandler.swift
//  CryptomatorIntents
//
//  Created by Philipp Schmid on 13.05.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation
import Intents

class SaveFileIntentHandler: NSObject, SaveFileIntentHandling {
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	func handle(intent: SaveFileIntent) async -> SaveFileIntentResponse {
		guard let vaultFolder = intent.folder, let vaultIdentifier = vaultFolder.vaultIdentifier, let folderIdentifier = vaultFolder.identifier else {
			return SaveFileIntentResponse(failureReason: LocalizedString.getValue("intents.saveFile.invalidFolder"))
		}
		guard let file = intent.file, let filename = file.validFilename else {
			return SaveFileIntentResponse(failureReason: LocalizedString.getValue("intents.saveFile.missingFile"))
		}
		guard let tmpFolderURL = FileManager.default.appGroupCacheDirectory?.appendingPathComponent(UUID().uuidString) else {
			return SaveFileIntentResponse(failureReason: LocalizedString.getValue("intents.saveFile.missingTemporaryFolder"))
		}
		let tmpFileURL = tmpFolderURL.appendingPathComponent(filename)
		defer {
			try? FileManager.default.removeItem(at: tmpFolderURL)
		}
		do {
			try FileManager.default.createDirectory(at: tmpFolderURL, withIntermediateDirectories: true, attributes: nil)
			try copy(file, to: tmpFileURL)
		} catch {
			DDLogError("Copy item to shared tmp folder failed with error: \(error)")
			return SaveFileIntentResponse(error: error)
		}

		let domainIdentifier = NSFileProviderDomainIdentifier(vaultIdentifier)
		do {
			try await importFile(at: tmpFileURL, toParentItemIdentifier: folderIdentifier, domainIdentifier: domainIdentifier)
		} catch NSFileProviderError.notAuthenticated {
			return SaveFileIntentResponse(failureReason: LocalizedString.getValue("intents.saveFile.lockedVault"))
		} catch NSFileProviderError.filenameCollision {
			if intent.shouldIgnoreExisting {
				// Ignore filename collision - warning this also ignores changes to existing files!
				return .success
			} else {
				return .failure(CocoaError(.fileWriteFileExists))
			}
		} catch FileProviderXPCConnectorError.domainNotFound {
			return SaveFileIntentResponse(failureReason: LocalizedString.getValue("intents.saveFile.selectedVaultNotFound"))
		} catch {
			return SaveFileIntentResponse(error: error)
		}
		return .success
	}

	@available(iOSApplicationExtension 14.0, *)
	func provideFolderOptionsCollection(for intent: SaveFileIntent) async throws -> INObjectCollection<VaultFolder> {
		// Returns an empty collection, since dynamic options are only supported to use the magic variable in the Shortcuts app
		return INObjectCollection(items: [])
	}

	@available(iOS, introduced: 13.0, deprecated: 14.0, message: "")
	func provideFolderOptions(for intent: SaveFileIntent, with completion: @escaping ([VaultFolder]?, Error?) -> Void) {
		// Returns an empty collection, since dynamic options are only supported to use the magic variable in the Shortcuts app
		completion([], nil)
	}

	@available(iOSApplicationExtension 14.0, *)
	func provideFileOptionsCollection(for intent: SaveFileIntent) async throws -> INObjectCollection<INFile> {
		return INObjectCollection(items: [])
	}

	@available(iOS, introduced: 13.0, deprecated: 14.0, message: "")
	func provideFileOptionsCollection(for intent: SaveFileIntent, with completion: @escaping ([INFile]?, Error?) -> Void) {
		// Returns an empty collection, since dynamic options are only supported to use the magic variable in the Shortcuts app
		completion([], nil)
	}

	private func copy(_ file: INFile, to destinationURL: URL) throws {
		guard let fileURL = file.fileURL else {
			try file.data.write(to: destinationURL)
			return
		}
		let shouldStopAccess = fileURL.startAccessingSecurityScopedResource()
		defer {
			if shouldStopAccess {
				fileURL.stopAccessingSecurityScopedResource()
			}
		}
		try FileManager.default.copyItem(at: fileURL, to: destinationURL)
	}

	private func importFile(at localURL: URL, toParentItemIdentifier parentItemIdentifier: String, domainIdentifier: NSFileProviderDomainIdentifier) async throws {
		let xpc: XPC<FileImporting> = try await fileProviderConnector.getXPC(serviceName: .fileImporting, domainIdentifier: domainIdentifier)
		defer {
			fileProviderConnector.invalidateXPC(xpc)
		}
		try await xpc.proxy.importFile(at: localURL, toParentItemIdentifier: parentItemIdentifier)
	}
}

extension SaveFileIntentResponse {
	static var success: SaveFileIntentResponse {
		SaveFileIntentResponse(code: .success, userActivity: nil)
	}

	static func failure(_ error: Error) -> SaveFileIntentResponse {
		return SaveFileIntentResponse(error: error)
	}

	convenience init(error: Error) {
		self.init(failureReason: error.localizedDescription)
	}

	convenience init(failureReason: String) {
		self.init(code: .failure, userActivity: nil)
		self.failureReason = failureReason
	}
}

extension CloudProviderType {
	var assetName: String {
		switch self {
		case .box:
			return "box-vault"
		case .dropbox:
			return "dropbox-vault"
		case .googleDrive:
			return "google-drive-vault"
		case let .localFileSystem(type):
			return type.assetName
		case let .microsoftGraph(type):
			return type.assetName
		case .pCloud:
			return "pcloud-vault"
		case .s3:
			return "s3-vault"
		case .webDAV:
			return "webdav-vault"
		}
	}
}

extension LocalFileSystemType {
	var assetName: String {
		switch self {
		case .custom:
			return "file-provider-vault"
		case .iCloudDrive:
			return "icloud-drive-vault"
		}
	}
}

extension MicrosoftGraphType {
	var assetName: String {
		switch self {
		case .oneDrive:
			return "onedrive-vault"
		case .sharePoint:
			return "sharepoint-vault"
		}
	}
}

extension INImage {
	convenience init(type: CloudProviderType) {
		self.init(named: type.assetName)
	}
}

extension SaveFileIntent {
	var shouldIgnoreExisting: Bool {
		return ignoreExisting as? Bool ?? false
	}
}

extension INFile {
	var validFilename: String? {
		let name = fileURL?.lastPathComponent ?? filename
		guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
			return nil
		}
		return name
	}
}

extension FileManager {
	var appGroupCacheDirectory: URL? {
		let appGroupDirectory = containerURL(forSecurityApplicationGroupIdentifier: CryptomatorConstants.appGroupName)
		return appGroupDirectory?.appendingPathComponent("Library/Caches")
	}
}
