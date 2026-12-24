//
//  CloudPath+NameCollision.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.09.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

public extension CloudPath {
	func createCollisionCloudPath(conflictResolvingAddition: String) -> CloudPath {
		let pathWithoutExtension = deletingPathExtension()
		// Without the extension, nothing is left of a name such as ".env", and the path then names the parent folder.
		guard !pathExtension.isEmpty, pathWithoutExtension.pathComponents.count == pathComponents.count else {
			return CloudPath("\(path) (\(conflictResolvingAddition))")
		}
		return CloudPath("\(pathWithoutExtension.path) (\(conflictResolvingAddition)).\(pathExtension)")
	}

	func createCollisionCloudPath() -> CloudPath {
		let conflictHash = UUID().uuidString.prefix(5)
		return createCollisionCloudPath(conflictResolvingAddition: String(conflictHash))
	}
}
