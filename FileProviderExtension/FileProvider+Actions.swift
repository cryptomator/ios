//
//  FileProvider+Actions.swift
//  FileProviderExtension
//
//  Created by Philipp Schmid on 03.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import CryptomatorFileProvider
import FileProvider
import Foundation

extension FileProviderExtension {
	override func importDocument(at fileURL: URL, toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
		DDLogDebug("FPExt: importDocument(withExtension: \(fileURL.pathExtension), toParentItemIdentifier: \(parentItemIdentifier.rawValue)) called")
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			logRequestFailure(of: "FPExt: importDocument into \(parentItemIdentifier.rawValue)", error: error)
			return completionHandler(nil, error)
		}
		// nonisolated(unsafe): fileproviderd reply block, invoked once from any thread
		nonisolated(unsafe) let completionHandler = completionHandler
		adapter.importDocument(at: fileURL, toParentItemIdentifier: parentItemIdentifier, completionHandler: { completionHandler($0, $1) })
	}

	override func createDirectory(withName directoryName: String, inParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
		DDLogDebug("FPExt: createDirectory(inParentItemIdentifier: \(parentItemIdentifier.rawValue)) called")
		let completionHandler = loggingFailure(for: parentItemIdentifier, completionHandler)
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			return completionHandler(nil, error)
		}
		adapter.createDirectory(withName: directoryName, inParentItemIdentifier: parentItemIdentifier, completionHandler: completionHandler)
	}

	override func renameItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toName itemName: String, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
		DDLogDebug("FPExt: renameItem(withIdentifier: \(itemIdentifier.rawValue)) called")
		let completionHandler = loggingFailure(for: itemIdentifier, completionHandler)
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			return completionHandler(nil, error)
		}
		adapter.renameItem(withIdentifier: itemIdentifier, toName: itemName, completionHandler: completionHandler)
	}

	override func reparentItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, newName: String?, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
		DDLogInfo("FPExt: reparentItem(withIdentifier: \(itemIdentifier.rawValue), toParentItemWithIdentifier: \(parentItemIdentifier.rawValue)) called")
		let completionHandler = loggingFailure(for: itemIdentifier, completionHandler)
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			return completionHandler(nil, error)
		}
		adapter.reparentItem(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: newName, completionHandler: completionHandler)
	}

	override func deleteItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping (Error?) -> Void) {
		DDLogDebug("FPExt: deleteItem(withIdentifier: \(itemIdentifier.rawValue)) called")
		let completionHandler = loggingFailure(for: itemIdentifier, completionHandler)
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			return completionHandler(error)
		}
		adapter.deleteItem(withIdentifier: itemIdentifier, completionHandler: completionHandler)
	}

	override func setFavoriteRank(_ favoriteRank: NSNumber?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
		DDLogDebug("FPExt: setFavoriteRank(_: \(String(describing: favoriteRank)), forItemIdentifier: \(itemIdentifier.rawValue)) called")
		let completionHandler = loggingFailure(for: itemIdentifier, completionHandler)
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			return completionHandler(nil, error)
		}
		adapter.setFavoriteRank(favoriteRank, forItemIdentifier: itemIdentifier, completionHandler: completionHandler)
	}

	override func setTagData(_ tagData: Data?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
		DDLogDebug("FPExt: setTagData(_: \(String(describing: tagData)), forItemIdentifier: \(itemIdentifier.rawValue)) called")
		let completionHandler = loggingFailure(for: itemIdentifier, completionHandler)
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			return completionHandler(nil, error)
		}
		adapter.setTagData(tagData, forItemIdentifier: itemIdentifier, completionHandler: completionHandler)
	}
}

/// fileproviderd's reply blocks are invoked once from any thread, which is why the returned handler can be `@Sendable`.
func loggingFailure(of action: String = #function, for itemIdentifier: NSFileProviderItemIdentifier?, _ completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> @Sendable (NSFileProviderItem?, Error?) -> Void {
	nonisolated(unsafe) let completionHandler = completionHandler
	return { item, error in
		logFailure(error, of: action, for: itemIdentifier)
		completionHandler(item, error)
	}
}

/// fileproviderd's reply blocks are invoked once from any thread, which is why the returned handler can be `@Sendable`.
func loggingFailure(of action: String = #function, for itemIdentifier: NSFileProviderItemIdentifier?, _ completionHandler: @escaping (Error?) -> Void) -> @Sendable (Error?) -> Void {
	nonisolated(unsafe) let completionHandler = completionHandler
	return { error in
		logFailure(error, of: action, for: itemIdentifier)
		completionHandler(error)
	}
}

func logFailure(_ error: Error?, of action: String, for itemIdentifier: NSFileProviderItemIdentifier?) {
	guard let error else {
		return
	}
	logRequestFailure(of: "FPExt: \(action) for \(itemIdentifier.logDescription)", error: error)
}

extension NSFileProviderItemIdentifier? {
	var logDescription: String {
		return self?.rawValue ?? "unknown item"
	}
}
