//
//  NewPasswordFieldCell.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit

class NewPasswordFieldCell: PasswordFieldCell {
	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		textField.textContentType = .newPassword
	}
}
