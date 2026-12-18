//
//  BaseHeaderFooterView.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 03.08.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import UIKit

class BaseHeaderFooterView: UITableViewHeaderFooterView, HeaderFooterViewModelConfiguring {
	weak var tableView: UITableView?

	var subscriber: AnyCancellable?

	func configure(with viewModel: HeaderFooterViewModel) {
		textLabel?.numberOfLines = 0
		subscriber = bind(viewModel.title) { view, text in
			view.textLabel?.text = text
		}
	}
}
