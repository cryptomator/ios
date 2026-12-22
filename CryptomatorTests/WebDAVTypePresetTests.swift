//
//  WebDAVTypePresetTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest
@testable import Cryptomator

@MainActor
class WebDAVTypePresetTests: XCTestCase {
	private struct AndroidPreset {
		let displayName: String
		let urlTemplate: String
		let hint: String?
	}

	/// Transcribed from Android's `WebDavProvider.kt`, `WebDavProviderVariant.kt` and `CloudTypeModel.kt` (cryptomator/android #680), except `hint`: this app's localization key for each preset Android shows a hint for.
	private let androidPresets: [WebDAVType: AndroidPreset] = [
		.oneAndOne: AndroidPreset(displayName: "1&1 Online-Speicher", urlTemplate: "{variant}", hint: nil),
		.disroot: AndroidPreset(displayName: "Disroot", urlTemplate: "https://cloud.disroot.org/remote.php/webdav", hint: "webDAVAuthentication.hint.disroot"),
		.freenetcloud: AndroidPreset(displayName: "freenetcloud", urlTemplate: "https://webmail.freenet.de/webdav", hint: nil),
		.gmx: AndroidPreset(displayName: "GMX MediaCenter", urlTemplate: "https://webdav.mc.gmx.net", hint: nil),
		.hiDriveIONOS: AndroidPreset(displayName: "HiDrive IONOS", urlTemplate: "https://webdav.hidrive.ionos.com", hint: "webDAVAuthentication.hint.hiDriveIONOS"),
		.hiDriveStrato: AndroidPreset(displayName: "HiDrive Strato", urlTemplate: "https://webdav.hidrive.strato.com", hint: "webDAVAuthentication.hint.hiDriveStrato"),
		.icedrive: AndroidPreset(displayName: "Icedrive", urlTemplate: "https://webdav.icedrive.io", hint: "webDAVAuthentication.hint.icedrive"),
		.kDrive: AndroidPreset(displayName: "kDrive", urlTemplate: "https://connect.drive.infomaniak.com", hint: "webDAVAuthentication.hint.kDrive"),
		.koofr: AndroidPreset(displayName: "Koofr", urlTemplate: "https://app.koofr.net/dav/Koofr", hint: "webDAVAuthentication.hint.koofr"),
		.magentaCloud: AndroidPreset(displayName: "MagentaCLOUD", urlTemplate: "https://magentacloud.de/remote.php/webdav", hint: "webDAVAuthentication.hint.magentaCloud"),
		.mailboxOrg: AndroidPreset(displayName: "mailbox.org", urlTemplate: "https://dav.mailbox.org/servlet/webdav.infostore", hint: nil),
		.mailRu: AndroidPreset(displayName: "Mail.Ru", urlTemplate: "https://webdav.cloud.mail.ru", hint: nil),
		.nextcloud: AndroidPreset(displayName: "Nextcloud", urlTemplate: "{server}/remote.php/webdav", hint: "webDAVAuthentication.hint.appPasswordWith2FA"),
		.openCloud: AndroidPreset(displayName: "OpenCloud", urlTemplate: "{server}/remote.php/dav/spaces/{space-id}", hint: "webDAVAuthentication.hint.openCloud"),
		.ownCloud: AndroidPreset(displayName: "ownCloud", urlTemplate: "{server}/remote.php/webdav", hint: "webDAVAuthentication.hint.appPasswordWith2FA"),
		.seafile: AndroidPreset(displayName: "Seafile", urlTemplate: "{server}/seafdav", hint: nil),
		.stack: AndroidPreset(displayName: "STACK", urlTemplate: "{server}/remote.php/webdav", hint: nil),
		.switchDrive: AndroidPreset(displayName: "SWITCHdrive", urlTemplate: "https://drive.switch.ch/remote.php/webdav", hint: nil),
		.syncwerk: AndroidPreset(displayName: "Syncwerk", urlTemplate: "https://app.syncwerk.com/seafdav", hint: nil),
		.webDE: AndroidPreset(displayName: "WEB.DE Online-Speicher", urlTemplate: "https://webdav.smartdrive.web.de", hint: nil),
		.woelkli: AndroidPreset(displayName: "wölkli", urlTemplate: "https://cloud.woelkli.com/remote.php/webdav", hint: nil),
		.yandexDisk: AndroidPreset(displayName: "Yandex Disk", urlTemplate: "https://webdav.yandex.com", hint: "webDAVAuthentication.hint.appPasswordWith2FA")
	]

	func testPresetsMatchAndroid() {
		XCTAssertEqual(Set(androidPresets.keys), Set(WebDAVType.presets).subtracting([.fastmail]))
		for (type, androidPreset) in androidPresets {
			XCTAssertEqual(androidPreset.displayName, type.displayName, "\(type)")
			XCTAssertEqual(androidPreset.urlTemplate, type.urlTemplate, "\(type)")
			XCTAssertEqual(androidPreset.urlTemplate.contains("{server}"), type.requiresServer, "\(type)")
			XCTAssertEqual(androidPreset.urlTemplate.contains("{space-id}"), type.requiresSpaceID, "\(type)")
			XCTAssertEqual(androidPreset.hint, type.hintKey, "\(type)")
			if let hintKey = type.hintKey {
				XCTAssertNotEqual(hintKey, LocalizedString.getValue(hintKey), "\(type)")
			}
			XCTAssertEqual(type == .oneAndOne ? [.oneAndOneDSL, .oneAndOneWebhosting] : [], type.variants, "\(type)")
		}
		XCTAssertEqual("https://sd2dav.1und1.de", WebDAVVariant.oneAndOneDSL.url)
		XCTAssertEqual("https://webdav.office.1und1.de", WebDAVVariant.oneAndOneWebhosting.url)
	}

	func testFastmailPreset() {
		XCTAssertEqual("https://myfiles.fastmail.com", WebDAVType.fastmail.urlTemplate)
		XCTAssertEqual("webDAVAuthentication.hint.fastmail", WebDAVType.fastmail.hintKey)
		XCTAssertNotEqual("webDAVAuthentication.hint.fastmail", LocalizedString.getValue("webDAVAuthentication.hint.fastmail"))
	}

	func testPresetsAreSortedByDisplayName() {
		XCTAssertEqual(["1&1 Online-Speicher", "Disroot", "Fastmail", "freenetcloud", "GMX MediaCenter", "HiDrive IONOS", "HiDrive Strato", "Icedrive", "kDrive", "Koofr", "MagentaCLOUD", "Mail.Ru", "mailbox.org", "Nextcloud", "OpenCloud", "ownCloud", "Seafile", "STACK", "SWITCHdrive", "Syncwerk", "WEB.DE Online-Speicher", "wölkli", "Yandex Disk"], WebDAVType.presets.map(\.displayName))
	}

	// MARK: - URL composition

	func testComposeURLAddsHTTPSAndKeepsPort() throws {
		XCTAssertEqual("https://cloud.example.org:8443/remote.php/webdav", try compose(.nextcloud, server: "  cloud.example.org:8443 "))
	}

	func testComposeURLKeepsSubPath() throws {
		XCTAssertEqual("https://example.org/nextcloud/remote.php/webdav", try compose(.nextcloud, server: "https://example.org/nextcloud/"))
		XCTAssertEqual("https://host/login-team/nextcloud/remote.php/webdav", try compose(.nextcloud, server: "https://host/login-team/nextcloud"))
	}

	func testComposeURLCutsPastedBrowserAndWebDAVPaths() throws {
		XCTAssertEqual("https://example.org/nextcloud/remote.php/webdav", try compose(.nextcloud, server: "https://example.org/nextcloud/index.php/apps/files/?dir=/&fileid=4"))
		XCTAssertEqual("https://example.org/remote.php/webdav", try compose(.ownCloud, server: "https://example.org/remote.php/dav/files/user/"))
		XCTAssertEqual("https://host/remote.php/webdav", try compose(.nextcloud, server: "https://host/login"))
		XCTAssertEqual("https://cloud.example.org:8443/remote.php/webdav", try compose(.nextcloud, server: "cloud.example.org:8443/login?next=https://cloud.example.org/files"))
		XCTAssertEqual("https://example.org/seafdav", try compose(.seafile, server: "https://example.org/seafdav/"))
		XCTAssertEqual("https://host/cloud/remote.php/webdav", try compose(.nextcloud, server: "https://host/cloud/%6Cogin?next=1"))
	}

	func testComposeURLKeepsSubPathUnderAppsOrLogin() throws {
		for path in ["/apps/nextcloud", "/login/nextcloud", "/apps"] {
			for pastedPath in ["", "/", "/remote.php/webdav", "/remote.php/dav/files/user/", "/index.php/apps/files/?dir=/", "/apps/files/files/4?dir=/", "/apps/dashboard/", "/apps/deck/#/board/3", "/login", "/login?redirect_url=/apps/files", "/login/challenge/totp"] {
				XCTAssertEqual("https://example.org\(path)/remote.php/webdav", try compose(.nextcloud, server: "https://example.org\(path)\(pastedPath)"), "\(path)\(pastedPath)")
			}
		}
		XCTAssertEqual("https://example.org/apps/seafile/seafdav", try compose(.seafile, server: "https://example.org/apps/seafile/seafdav"))
	}

	func testComposeURLCutsSeafileLoginPage() throws {
		XCTAssertEqual("https://cloud.example.org/seafdav", try compose(.seafile, server: "https://cloud.example.org/accounts/login/?next=/"))
		XCTAssertEqual("https://cloud.example.org/apps/seafile/seafdav", try compose(.seafile, server: "https://cloud.example.org/apps/seafile/accounts/login"))
		XCTAssertEqual("https://example.org/accounts/remote.php/webdav", try compose(.nextcloud, server: "https://example.org/accounts/login"))
	}

	func testComposeURLRejectsQueryWithoutMarkerSegment() {
		XCTAssertThrowsError(try compose(.nextcloud, server: "https://host/nextcloud?next=/remote.php/webdav")) { error in
			XCTAssertEqual(.invalidServerAddress, error as? WebDAVAuthenticationError)
		}
		XCTAssertThrowsError(try compose(.nextcloud, server: "https://host/#files"))
		XCTAssertThrowsError(try compose(.nextcloud, server: "https://host/apps/nextcloud/?dir=/"))
	}

	func testComposeURLKeepsIPv6HostAndPort() throws {
		XCTAssertEqual("https://[::1]:8443/cloud/remote.php/webdav", try compose(.nextcloud, server: "https://[::1]:8443/cloud/remote.php/dav/files/user/"))
		XCTAssertEqual("http://[fe80::1%25252]:8080/remote.php/webdav", try compose(.nextcloud, server: "http://[fe80::1%25252]:8080"))
	}

	func testComposeURLRejectsUserInfoAndEmptyHost() {
		for server in ["https://user:password@example.org", "https://%FF@example.org", "https://", "https:///path", "ftp://example.org"] {
			XCTAssertThrowsError(try compose(.nextcloud, server: server), server) { error in
				XCTAssertEqual(.invalidServerAddress, error as? WebDAVAuthenticationError, server)
			}
		}
	}

	func testComposeURLEncodesSpaceID() throws {
		XCTAssertEqual("https://cloud.example.org/remote.php/dav/spaces/a%2Fb%20c%24d", try compose(.openCloud, server: "cloud.example.org", spaceID: " a/b c$d "))
	}

	func testComposeURLRejectsInvalidSpaceID() {
		for spaceID in ["", "  ", ".", ".."] {
			XCTAssertThrowsError(try compose(.openCloud, server: "cloud.example.org", spaceID: spaceID), spaceID) { error in
				XCTAssertEqual(.invalidSpaceID, error as? WebDAVAuthenticationError, spaceID)
			}
		}
	}

	func testComposeURLUsesVariant() throws {
		XCTAssertEqual("https://sd2dav.1und1.de", try WebDAVType.oneAndOne.composeURL(server: "", spaceID: "", variant: .oneAndOneDSL).absoluteString)
		XCTAssertEqual("https://webdav.office.1und1.de", try WebDAVType.oneAndOne.composeURL(server: "", spaceID: "", variant: .oneAndOneWebhosting).absoluteString)
		XCTAssertThrowsError(try WebDAVType.oneAndOne.composeURL(server: "", spaceID: "", variant: nil))
	}

	func testComposeURLOfFixedHost() throws {
		XCTAssertEqual("https://app.koofr.net/dav/Koofr", try compose(.koofr, server: "ignored"))
	}

	private func compose(_ type: WebDAVType, server: String, spaceID: String = "") throws -> String {
		try type.composeURL(server: server, spaceID: spaceID, variant: nil).absoluteString
	}
}

extension WebDAVAuthenticationError: @MainActor Equatable {
	public static func == (lhs: WebDAVAuthenticationError, rhs: WebDAVAuthenticationError) -> Bool {
		switch (lhs, rhs) {
		case (.invalidInput, .invalidInput), (.httpConnection, .httpConnection), (.invalidServerAddress, .invalidServerAddress), (.invalidSpaceID, .invalidSpaceID), (.credentialBelongsToAnotherAccount, .credentialBelongsToAnotherAccount), (.notWebDAVFolder, .notWebDAVFolder):
			return true
		case let (.untrustedCertificate(lhsCertificate, lhsURL), .untrustedCertificate(rhsCertificate, rhsURL)):
			return lhsCertificate == rhsCertificate && lhsURL == rhsURL
		default:
			return false
		}
	}
}
