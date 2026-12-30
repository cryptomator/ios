//
//  URL+UUIDName.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

extension URL {
	var isNamedByUUID: Bool {
		return UUID(uuidString: lastPathComponent)?.uuidString == lastPathComponent
	}

	/// Also `false` if the item can't be read.
	var isFolderNamedByUUID: Bool {
		guard isNamedByUUID else {
			return false
		}
		return (try? resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
	}
}
