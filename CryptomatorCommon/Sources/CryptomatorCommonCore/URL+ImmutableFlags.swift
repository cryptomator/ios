//
//  URL+ImmutableFlags.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

public extension URL {
	/// Removes the item with everything below it. A file of a vault can be immutable, and neither it nor its folder can be removed then.
	func removeWithImmutableFiles() throws {
		var url = self
		// A value that was read before `FileManager` changed the flag is outdated.
		url.removeAllCachedResourceValues()
		url.clearImmutableFlag()
		let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isUserImmutableKey])
		while let descendant = enumerator?.nextObject() as? URL {
			descendant.clearImmutableFlag()
		}
		try FileManager.default.removeItem(at: url)
	}

	/// Leaves an error out, because an item that is still immutable makes the removal fail.
	private func clearImmutableFlag() {
		guard (try? resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable == true else {
			return
		}
		var url = self
		var values = URLResourceValues()
		values.isUserImmutable = false
		try? url.setResourceValues(values)
	}
}
