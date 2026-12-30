//
//  UploadProgressCell.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import UIKit

class UploadProgressCellViewModel: BindableTableViewCellViewModel {
	override var type: ConfigurableTableViewCell.Type {
		return UploadProgressCell.self
	}

	/// `nil` while nothing is being uploaded.
	let progress = Bindable<Float?>(nil)

	func show(_ pendingUploads: PendingUploads) {
		title.value = pendingUploads.countText
		progress.value = pendingUploads.isUploading ? Float(pendingUploads.progress) : nil
	}
}

class UploadProgressCell: TableViewCell {
	private let progressView = UIProgressView(progressViewStyle: .default)
	private let titleLabel = UILabel()

	override func configure(with viewModel: TableViewCellViewModel) {
		guard let viewModel = viewModel as? UploadProgressCellViewModel else {
			return
		}
		titleLabel.font = .preferredFont(forTextStyle: .body)
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.numberOfLines = 0
		progressView.progressTintColor = .cryptomatorPrimary
		let stackView = UIStackView(arrangedSubviews: [titleLabel, progressView])
		stackView.axis = .vertical
		stackView.spacing = 8
		stackView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stackView)
		NSLayoutConstraint.activate([
			stackView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
			stackView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
			stackView.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
			stackView.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor)
		])
		selectionStyle = .none
		viewModel.title.$value.assign(to: \.text, on: titleLabel).store(in: &subscribers)
		viewModel.progress.$value.sink { [progressView] progress in
			progressView.isHidden = progress == nil
			progressView.setProgress(progress ?? 0, animated: progressView.window != nil)
		}.store(in: &subscribers)
	}
}
