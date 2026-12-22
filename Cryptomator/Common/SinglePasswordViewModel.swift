//
//  SinglePasswordViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import Foundation

class SinglePasswordViewModel: SingleSectionTableViewModel, ReturnButtonSupport {
	var lastReturnButtonPressed: AnyPublisher<Void, Never> {
		return setupReturnButtonSupport(for: [passwordCellViewModel], subscribers: &subscribers)
	}

	override var cells: [TableViewCellViewModel] {
		return [passwordCellViewModel]
	}

	var enableConfirmButton: AnyPublisher<Bool, Never> {
		return passwordCellViewModel.input.$value.map { input in
			return !input.isEmpty
		}.eraseToAnyPublisher()
	}

	var password: String {
		return passwordCellViewModel.input.value
	}

	var passwordFooterHint: String {
		return ""
	}

	let passwordCellViewModel = TextFieldCellViewModel(type: .password, isInitialFirstResponder: true)
	var showsIncorrectPasswordError = false

	private lazy var subscribers = Set<AnyCancellable>()
}
