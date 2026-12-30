//
//  LoadingWithLabelCell.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 05.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import UIKit

class LoadingWithLabelCell: TableViewCell {
	private lazy var loadingIndicator: UIActivityIndicatorView = {
		let loadingIndicator = UIActivityIndicatorView(style: .medium)
		loadingIndicator.hidesWhenStopped = true
		return loadingIndicator
	}()

	private var isLoading: Bool {
		get {
			loadingIndicator.isAnimating
		}
		set {
			if newValue {
				detailTextLabel?.text = nil
				accessoryView = loadingIndicator
				loadingIndicator.startAnimating()
			} else {
				accessoryView = nil
				loadingIndicator.stopAnimating()
			}
		}
	}

	override init(style _: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: .value1, reuseIdentifier: reuseIdentifier)
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func configure(with viewModel: TableViewCellViewModel) {
		super.configure(with: viewModel)
		guard let loadingWithLabelCellViewModel = viewModel as? LoadingWithLabelCellViewModel else {
			return
		}
		loadingWithLabelCellViewModel.isLoading.$value.assign(to: \.isLoading, onWeak: self).store(in: &subscribers)
	}
}
