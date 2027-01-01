//
//  SMBShareListViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

class SMBShareListViewModel {
	enum Purpose {
		/// Signs in to the chosen share and saves the login. Returns `nil` if the user doesn't want to save it.
		case login((String, ChangedVaultsQuestion) async throws -> SMBCredential?)
		/// Only takes over the choice.
		case selection((String) -> Void)
	}

	let shares: [String]
	let selectedShare: String?
	let purpose: Purpose

	init(shares: [String], selectedShare: String?, purpose: Purpose) {
		self.shares = shares.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
		self.selectedShare = selectedShare
		self.purpose = purpose
	}
}
