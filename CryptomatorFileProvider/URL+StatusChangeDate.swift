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
}
