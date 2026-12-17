//
//  HeaderFooterViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 03.08.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import UIKit

protocol HeaderFooterViewModel {
	var viewType: HeaderFooterViewModelConfiguring.Type { get }
	var title: Bindable<String?> { get }
}

protocol HeaderFooterViewModelConfiguring: UIView {
	func configure(with viewModel: HeaderFooterViewModel)
	var tableView: UITableView? { get set }
}

extension HeaderFooterViewModelConfiguring {
	/// Applies the current value at once and relayouts the table only for later changes.
	/// On iOS 27.3, a batch update rebuilds every footer through the data source, which configures a new view each time. A relayout for the value replayed on subscribing would therefore trigger the next one endlessly.
	/// An unchanged value still relayouts. A change made while the table is off screen skips the relayout, and the view model re-sending its value when the screen reappears is what re-measures that footer.
	func bind<Value>(_ bindable: Bindable<Value>, apply: @escaping (Self, Value) -> Void) -> AnyCancellable {
		apply(self, bindable.value)
		return bindable.$value.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] value in
			guard let self else {
				return
			}
			apply(self, value)
			setNeedsLayout()
			guard tableView?.window != nil else {
				return
			}
			// An empty batch update makes the table re-measure the footer.
			UIView.performWithoutAnimation {
				self.tableView?.performBatchUpdates(nil)
			}
		}
	}
}

class BaseHeaderFooterViewModel: HeaderFooterViewModel {
	var viewType: HeaderFooterViewModelConfiguring.Type {
		return BaseHeaderFooterView.self
	}

	let title: Bindable<String?>

	init(title: String) {
		self.title = Bindable(title)
	}
}
