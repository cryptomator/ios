//
//  CacheChangeNotification.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import notify

/// A Darwin notification, because the app can't observe the changes that the File Provider extension makes to a vault's database.
public enum CacheChangeNotification {
	private static let name = "\(CryptomatorConstants.appGroupName).cacheDidChange"

	/// Delivers on the main queue.
	public static var publisher: AnyPublisher<Void, Never> {
		return Deferred { () -> AnyPublisher<Void, Never> in
			let subject = PassthroughSubject<Void, Never>()
			var token = NOTIFY_TOKEN_INVALID
			notify_register_dispatch(name, &token, .main) { _ in
				subject.send()
			}
			return subject.handleEvents(receiveCancel: { [token] in
				notify_cancel(token)
			}).eraseToAnyPublisher()
		}.eraseToAnyPublisher()
	}

	public static func post() {
		notify_post(name)
	}
}
