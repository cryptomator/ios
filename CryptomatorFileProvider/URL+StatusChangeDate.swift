//
//  URL+StatusChangeDate.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

extension URL {
	/// Unlike the modification date, no app can set it.
	func getStatusChangeDate() -> Date? {
		var url = self
		url.removeAllCachedResourceValues()
		return try? url.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate
	}

	/// Returns `nil` if the file doesn't show when it was saved, such as while an app has it mapped for writing. The status change date doesn't show the latest change then, and the file has no generation identifier.
	func getSaveDate() -> Date? {
		guard (try? generationIdentifier()) != nil else {
			return nil
		}
		return getStatusChangeDate()
	}
}
