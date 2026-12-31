//
//  FileLookupRegisterTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import FileProvider
import XCTest
@testable import CryptomatorFileProvider

class FileLookupRegisterTests: XCTestCase {
	private let register = FileLookupRegister()
	private let identifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)
	private let url = URL(fileURLWithPath: "/2/Test.txt")

	func testLastLookupCounts() {
		XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: url))

		register.recordLookup(byIdentifierOf: identifier, at: url)
		register.recordLookup(byPathOf: identifier, at: url)
		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: url))

		register.recordLookup(byPathOf: identifier, at: url)
		register.recordLookup(byIdentifierOf: identifier, at: url)
		XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: url))
	}

	func testAccessConsumesTheLookup() {
		register.recordLookup(byPathOf: identifier, at: url)
		register.recordLookup(byPathOf: identifier, at: url)

		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: url))
		XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: url))
	}

	func testEnumeratorTakesBackItsOwnLookup() {
		let formerURL = URL(fileURLWithPath: "/2/Former.txt")

		register.recordLookup(byIdentifierOf: identifier, at: url)
		register.recordLookup(byPathOf: identifier, at: url)
		register.recordEnumerator(for: identifier)
		XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: url))

		// One lookup is for the enumerator and one for the access.
		register.recordLookup(byPathOf: identifier, at: url)
		register.recordLookup(byPathOf: identifier, at: url)
		register.recordEnumerator(for: identifier)
		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: url))

		register.recordLookup(byPathOf: identifier, at: url)
		register.recordLookup(byPathOf: identifier, at: formerURL)
		register.recordEnumerator(for: identifier)
		XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: formerURL))
		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: url))

		register.recordLookup(byPathOf: identifier, at: url)
		register.recordEnumerator(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3))
		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: url))
	}

	func testItemsAndVaultsStayApart() {
		let others = [
			NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3),
			NSFileProviderItemIdentifier(domainIdentifier: NSFileProviderDomainIdentifier("Other"), itemID: 2)
		]
		register.recordLookup(byPathOf: identifier, at: url)

		for other in others {
			register.recordLookup(byIdentifierOf: other, at: url)
			XCTAssertEqual(.byIdentifier, register.consumeLookup(of: other, at: url))
			register.recordLookup(byPathOf: other, at: url)
			XCTAssertEqual(.byPath, register.consumeLookup(of: other, at: url))
		}
		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: url))
	}

	func testNamesOfAnItemStayApart() {
		let formerURL = URL(fileURLWithPath: "/2/Former.txt")

		register.recordLookup(byIdentifierOf: identifier, at: url)
		register.recordLookup(byPathOf: identifier, at: formerURL)
		XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: url))
		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: formerURL))

		register.recordLookup(byPathOf: identifier, at: formerURL)
		register.recordLookup(byIdentifierOf: identifier, at: url)
		XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: url))
		XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: formerURL))

		for url in [url, formerURL] {
			register.recordLookup(byPathOf: identifier, at: url)
		}
		for url in [url, formerURL] {
			XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: url))
		}
	}

	func testSpellingsOfANameAreTheSameFile() throws {
		let composedURL = try XCTUnwrap(URL(string: "file:///2/Caf%C3%A9.txt"))
		let decomposedURL = try XCTUnwrap(URL(string: "file:///2/Cafe%CC%81.txt"))
		XCTAssertNotEqual(composedURL, decomposedURL)

		for (lookedUpURL, accessedURL) in [(composedURL, decomposedURL), (decomposedURL, composedURL)] {
			register.recordLookup(byPathOf: identifier, at: lookedUpURL)
			XCTAssertEqual(.byPath, register.consumeLookup(of: identifier, at: accessedURL))

			register.recordLookup(byPathOf: identifier, at: lookedUpURL)
			register.recordLookup(byIdentifierOf: identifier, at: accessedURL)
			XCTAssertEqual(.byIdentifier, register.consumeLookup(of: identifier, at: lookedUpURL))
		}
	}
}
