//
//  ReplacedVersionProtection.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

/**
 Whether a save of a file may be based on the version that the file replaced, so that the newer version has to stay in the cloud as a copy.

 The system's lookup right before an access tells who asks. Files and the thumbnail service look the file up by identifier, an app that reads it by path. An app that opens the file anew comes by path well before it saves, while Preview with an old document comes by path only right before the save. Quick Look never comes by path when it opens a file. Apple doesn't document this order. It was observed on iOS 26 and 27.
 */
enum ReplacedVersionProtection: Equatable {
	/// Every save keeps the other version. That holds until an access counts, and again once a save was judged to need the copy. It also holds while an access may go unrecorded, unless an access by path counted before.
	case full
	/// Only accesses by identifier counted. The state still matters after its deadline, because the next access by path can belong to the save of an old document and then sets a new deadline.
	case weak(saveDeadline: Date)
	/// An access by path counted. It came from an app that opened the file, or from one that is about to save an old document.
	case ended(saveDeadline: Date)
	/// The file replaced no other version, or its last save was judged to need no copy. Also after a second access by path, because the first one then came from an app that opened the file, and once an edit was registered, because its record then tells what the edit is based on.
	case none

	/// Returns the protection after an access that was given the file. `LocalCachedFileInfo.recordAccess` decides which accesses count.
	func after(_ kind: FileAccessKind, saveDeadline: Date) -> ReplacedVersionProtection {
		switch (self, kind) {
		case (.full, .byIdentifier), (.weak, .byIdentifier):
			return .weak(saveDeadline: saveDeadline)
		case (.full, .byPath), (.weak, .byPath):
			return .ended(saveDeadline: saveDeadline)
		case (.ended, .byIdentifier):
			return self
		case (.ended, .byPath), (.none, _):
			return .none
		}
	}

	/// Returns the protection for as long as an access may go unrecorded. An app can save an old document after such an access, so the deadline of earlier accesses by identifier says nothing. After an access by path, the deadline stays, because recording another access wouldn't protect more either.
	func assumingUnrecordedAccess() -> ReplacedVersionProtection {
		if case .weak = self {
			return .full
		}
		return self
	}

	/**
	 Returns `full` if a save may be based on the replaced version, otherwise `none`.

	 - Parameter savedAt: `nil` if the file doesn't show when it was saved.
	 */
	func judged(savedAt: Date?) -> ReplacedVersionProtection {
		switch self {
		case .full:
			return .full
		case let .weak(saveDeadline), let .ended(saveDeadline):
			return Self.isSave(at: savedAt, before: saveDeadline) ? .full : .none
		case .none:
			return .none
		}
	}

	private static func isSave(at savedAt: Date?, before saveDeadline: Date) -> Bool {
		guard let savedAt else {
			return true
		}
		return savedAt < saveDeadline
	}
}
