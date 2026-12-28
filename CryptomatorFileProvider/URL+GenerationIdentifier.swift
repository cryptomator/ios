//
//  URL+GenerationIdentifier.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

extension URL {
	/// Changes with every write to the file's contents, even if the modification date is restored afterwards. Also changes when an app maps the file for writing, even if it writes nothing. `nil` if there is no file, if its volume has no such identifiers, or as long as the file is mapped for writing.
	func generationIdentifier() throws -> Data? {
		var url = self
		url.removeAllCachedResourceValues()
		do {
			return try url.resourceValues(forKeys: [.generationIdentifierKey]).generationIdentifier as? Data
		} catch CocoaError.fileReadNoSuchFile {
			return nil
		}
	}
}
