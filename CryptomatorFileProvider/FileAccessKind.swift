//
//  FileAccessKind.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

/// How the system looked up a file right before `startProvidingItem(at:)`. `ReplacedVersionProtection` describes what that tells.
public enum FileAccessKind: Sendable {
	case byPath
	case byIdentifier
}
