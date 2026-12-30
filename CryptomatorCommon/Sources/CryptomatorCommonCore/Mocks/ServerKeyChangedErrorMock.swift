//
//  ServerKeyChangedErrorMock.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import CryptomatorCloudAccessSFTP

/// For tests of targets that don't link the SFTP library.
let serverKeyChangedErrorMock: Error = SFTPError.hostKeyMismatch
#endif
