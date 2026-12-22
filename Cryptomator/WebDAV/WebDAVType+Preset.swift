//
//  WebDAVType+Preset.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

nonisolated enum WebDAVVariant: CaseIterable {
	case oneAndOneDSL
	case oneAndOneWebhosting

	var type: WebDAVType {
		switch self {
		case .oneAndOneDSL, .oneAndOneWebhosting:
			return .oneAndOne
		}
	}

	var displayName: String {
		switch self {
		case .oneAndOneDSL:
			return "DSL"
		case .oneAndOneWebhosting:
			return "Webhosting"
		}
	}

	var url: String {
		switch self {
		case .oneAndOneDSL:
			return "https://sd2dav.1und1.de"
		case .oneAndOneWebhosting:
			return "https://webdav.office.1und1.de"
		}
	}
}

nonisolated extension WebDAVType {
	private static let serverPlaceholder = "{server}"
	private static let spaceIDPlaceholder = "{space-id}"
	private static let variantPlaceholder = "{variant}"
	private static let endpointMarkers: Set<String> = ["remote.php", "index.php", "seafdav"]
	/// The Nextcloud and ownCloud pages that may follow each segment. Not exhaustive: an unlisted name under `/apps` is taken for the server's installation path.
	private static let browserPages: [String: Set<String>] = [
		"apps": ["activity", "analytics", "bookmarks", "calendar", "collectives", "contacts", "cookbook", "cospend", "dashboard", "deck", "external", "files", "forms", "gallery", "mail", "maps", "memories", "music", "news", "notes", "onlyoffice", "passwords", "photos", "polls", "richdocuments", "spreed", "tables", "tasks"],
		"login": ["challenge", "flow", "selectchallenge", "v2"]
	]

	static var presets: [WebDAVType] {
		allCases.filter { $0 != .custom }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
	}

	var displayName: String {
		switch self {
		case .custom:
			return "WebDAV"
		case .oneAndOne:
			return "1&1 Online-Speicher"
		case .disroot:
			return "Disroot"
		case .fastmail:
			return "Fastmail"
		case .freenetcloud:
			return "freenetcloud"
		case .gmx:
			return "GMX MediaCenter"
		case .hiDriveIONOS:
			return "HiDrive IONOS"
		case .hiDriveStrato:
			return "HiDrive Strato"
		case .icedrive:
			return "Icedrive"
		case .kDrive:
			return "kDrive"
		case .koofr:
			return "Koofr"
		case .magentaCloud:
			return "MagentaCLOUD"
		case .mailboxOrg:
			return "mailbox.org"
		case .mailRu:
			return "Mail.Ru"
		case .nextcloud:
			return "Nextcloud"
		case .openCloud:
			return "OpenCloud"
		case .ownCloud:
			return "ownCloud"
		case .seafile:
			return "Seafile"
		case .stack:
			return "STACK"
		case .switchDrive:
			return "SWITCHdrive"
		case .syncwerk:
			return "Syncwerk"
		case .webDE:
			return "WEB.DE Online-Speicher"
		case .woelkli:
			return "wölkli"
		case .yandexDisk:
			return "Yandex Disk"
		}
	}

	var urlTemplate: String? {
		switch self {
		case .custom:
			return nil
		case .oneAndOne:
			return Self.variantPlaceholder
		case .disroot:
			return "https://cloud.disroot.org/remote.php/webdav"
		case .fastmail:
			return "https://myfiles.fastmail.com"
		case .freenetcloud:
			return "https://webmail.freenet.de/webdav"
		case .gmx:
			return "https://webdav.mc.gmx.net"
		case .hiDriveIONOS:
			return "https://webdav.hidrive.ionos.com"
		case .hiDriveStrato:
			return "https://webdav.hidrive.strato.com"
		case .icedrive:
			return "https://webdav.icedrive.io"
		case .kDrive:
			return "https://connect.drive.infomaniak.com"
		case .koofr:
			return "https://app.koofr.net/dav/Koofr"
		case .magentaCloud:
			return "https://magentacloud.de/remote.php/webdav"
		case .mailboxOrg:
			return "https://dav.mailbox.org/servlet/webdav.infostore"
		case .mailRu:
			return "https://webdav.cloud.mail.ru"
		case .nextcloud, .ownCloud, .stack:
			return "\(Self.serverPlaceholder)/remote.php/webdav"
		case .openCloud:
			return "\(Self.serverPlaceholder)/remote.php/dav/spaces/\(Self.spaceIDPlaceholder)"
		case .seafile:
			return "\(Self.serverPlaceholder)/seafdav"
		case .switchDrive:
			return "https://drive.switch.ch/remote.php/webdav"
		case .syncwerk:
			return "https://app.syncwerk.com/seafdav"
		case .webDE:
			return "https://webdav.smartdrive.web.de"
		case .woelkli:
			return "https://cloud.woelkli.com/remote.php/webdav"
		case .yandexDisk:
			return "https://webdav.yandex.com"
		}
	}

	var requiresServer: Bool {
		urlTemplate?.contains(Self.serverPlaceholder) ?? false
	}

	var requiresSpaceID: Bool {
		urlTemplate?.contains(Self.spaceIDPlaceholder) ?? false
	}

	var variants: [WebDAVVariant] {
		WebDAVVariant.allCases.filter { $0.type == self }
	}

	var hintKey: String? {
		switch self {
		case .nextcloud, .ownCloud, .yandexDisk:
			return "webDAVAuthentication.hint.appPasswordWith2FA"
		case .disroot:
			return "webDAVAuthentication.hint.disroot"
		case .fastmail:
			return "webDAVAuthentication.hint.fastmail"
		case .hiDriveIONOS:
			return "webDAVAuthentication.hint.hiDriveIONOS"
		case .hiDriveStrato:
			return "webDAVAuthentication.hint.hiDriveStrato"
		case .icedrive:
			return "webDAVAuthentication.hint.icedrive"
		case .kDrive:
			return "webDAVAuthentication.hint.kDrive"
		case .koofr:
			return "webDAVAuthentication.hint.koofr"
		case .magentaCloud:
			return "webDAVAuthentication.hint.magentaCloud"
		case .openCloud:
			return "webDAVAuthentication.hint.openCloud"
		case .custom, .oneAndOne, .freenetcloud, .gmx, .mailboxOrg, .mailRu, .seafile, .stack, .switchDrive, .syncwerk, .webDE, .woelkli:
			return nil
		}
	}

	func composeURL(server: String, spaceID: String, variant: WebDAVVariant?) throws -> URL {
		guard var url = urlTemplate else {
			throw WebDAVAuthenticationError.invalidInput
		}
		if requiresServer {
			url = try url.replacingOccurrences(of: Self.serverPlaceholder, with: serverURL(from: server))
		}
		if requiresSpaceID {
			url = try url.replacingOccurrences(of: Self.spaceIDPlaceholder, with: Self.encodedSpaceID(from: spaceID))
		}
		if url.contains(Self.variantPlaceholder) {
			guard let variant = variant, variant.type == self else {
				throw WebDAVAuthenticationError.invalidInput
			}
			url = url.replacingOccurrences(of: Self.variantPlaceholder, with: variant.url)
		}
		guard let composedURL = URL(string: url) else {
			throw WebDAVAuthenticationError.invalidServerAddress
		}
		return composedURL
	}

	/// Composes the URL from a server base that answered as this product, so the base is kept as is rather than cut before a path marker. Returns nil for a type whose URL needs more than a server address.
	func composeURL(detectedServerBase: URL) -> URL? {
		guard requiresServer, !requiresSpaceID, let urlTemplate else {
			return nil
		}
		return URL(string: urlTemplate.replacingOccurrences(of: Self.serverPlaceholder, with: detectedServerBase.absoluteString))
	}

	/**
	 Returns the server's base URL, adding `https://` when the input has no scheme. A pasted WebDAV or browser path that `pastedPathIndex` recognizes is cut, along with the query and fragment. A query or fragment without such a path is rejected.
	 */
	private func serverURL(from server: String) throws -> String {
		guard var components = URLComponents(serverAddress: server) else {
			throw WebDAVAuthenticationError.invalidServerAddress
		}
		var segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
		if let pastedPathIndex = pastedPathIndex(in: segments.map(Self.decodedSegment)) {
			segments = Array(segments[..<pastedPathIndex])
			components.percentEncodedQuery = nil
			components.percentEncodedFragment = nil
		} else if components.percentEncodedQuery != nil || components.percentEncodedFragment != nil {
			throw WebDAVAuthenticationError.invalidServerAddress
		}
		components.percentEncodedPath = segments.map { "/\($0)" }.joined()
		guard let serverURL = components.url?.absoluteString else {
			throw WebDAVAuthenticationError.invalidServerAddress
		}
		return serverURL
	}

	/// The server itself may be installed under `/apps` or `/login`, so such a segment only starts a browser page if a known page follows, or if `login` is the last segment. The last match wins, because the installation path comes before the page.
	private func pastedPathIndex(in segments: [String]) -> Int? {
		if let endpointIndex = segments.firstIndex(where: Self.endpointMarkers.contains) {
			return endpointIndex
		}
		let browserPageIndex = segments.indices.last { index in
			guard let pages = Self.browserPages[segments[index]] else {
				return false
			}
			guard index + 1 < segments.endIndex else {
				return segments[index] == "login"
			}
			return pages.contains(segments[index + 1])
		}
		guard let browserPageIndex else {
			return nil
		}
		let isSeafileLogin = self == .seafile && segments[browserPageIndex] == "login" && segments[..<browserPageIndex].last == "accounts"
		return isSeafileLogin ? browserPageIndex - 1 : browserPageIndex
	}

	/// Deliberately looser than `pastedPathIndex`: the server's base may end before this segment, but the caller has to verify that it does.
	static func isServerPathMarker(_ percentEncodedSegment: some StringProtocol) -> Bool {
		let segment = decodedSegment(String(percentEncodedSegment))
		return endpointMarkers.contains(segment) || browserPages[segment] != nil
	}

	private static func decodedSegment(_ percentEncodedSegment: String) -> String {
		percentEncodedSegment.removingPercentEncoding ?? percentEncodedSegment
	}

	private static func encodedSpaceID(from spaceID: String) throws -> String {
		let trimmedSpaceID = spaceID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmedSpaceID.isEmpty, trimmedSpaceID != ".", trimmedSpaceID != "..",
		      let encodedSpaceID = trimmedSpaceID.addingPercentEncoding(withAllowedCharacters: .urlPathSegmentAllowed) else {
			throw WebDAVAuthenticationError.invalidSpaceID
		}
		return encodedSpaceID
	}
}

private nonisolated extension CharacterSet {
	static let urlPathSegmentAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
}
