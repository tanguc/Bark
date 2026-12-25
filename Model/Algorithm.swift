//
//  Algorithm.swift
//  Bark
//
//  Created by huangfeng on 2023/2/23.
//  Copyright © 2023 Fin. All rights reserved.
//

import CommonCrypto
import CryptoKit
import Foundation

enum Algorithm: String {
    case aes128 = "AES128"
    case aes192 = "AES192"
    case aes256 = "AES256"

    var modes: [String] {
        switch self {
        case .aes128, .aes192, .aes256:
            return ["CBC", "ECB", "GCM"]
        }
    }

    var keyLength: Int {
        switch self {
        case .aes128:
            return 16
        case .aes192:
            return 24
        case .aes256:
            return 32
        }
    }
}

struct CryptoSettingFields: Codable {
    let algorithm: String
    let mode: String
    let padding: String
    let key: String?
    var iv: String?
}

struct AESCryptoModel {
    private enum Mode {
        case cbc(iv: Data)
        case ecb
        case gcm(iv: Data)
    }

    private let key: Data
    private let mode: Mode
    private let pkcs7: Bool

    @discardableResult
    static func validate(cryptoFields: CryptoSettingFields) throws -> String {
        guard let algorithm = Algorithm(rawValue: cryptoFields.algorithm) else {
            throw "Invalid algorithm"
        }
        guard let key = cryptoFields.key, algorithm.keyLength == key.count else {
            throw String(format: "enterKey".localized, algorithm.keyLength)
        }
        guard algorithm.modes.contains(cryptoFields.mode) else {
            throw "Invalid Mode"
        }
        guard ["noPadding", "pkcs7"].contains(cryptoFields.padding) else {
            throw "Invalid Padding"
        }
        return key
    }

    /// 校验 iv 的长度并返回，CBC/GCM 必须传 iv
    private static func iv(for fields: CryptoSettingFields) throws -> String {
        guard ["CBC", "GCM"].contains(fields.mode) else {
            return ""
        }
        let expectIVLength = ["CBC": 16, "GCM": 12][fields.mode] ?? 0
        guard let ivField = fields.iv, ivField.count == expectIVLength else {
            throw String(format: "enterIv".localized, expectIVLength)
        }
        return ivField
    }

    init(cryptoFields: CryptoSettingFields) throws {
        let key = try AESCryptoModel.validate(cryptoFields: cryptoFields)
        let iv = try AESCryptoModel.iv(for: cryptoFields)

        switch cryptoFields.mode {
        case "CBC":
            self.mode = .cbc(iv: Data(iv.utf8))
        case "ECB":
            self.mode = .ecb
        case "GCM":
            self.mode = .gcm(iv: Data(iv.utf8))
        default:
            throw "Invalid Mode"
        }
        self.key = Data(key.utf8)
        self.pkcs7 = cryptoFields.padding == "pkcs7"

        // the lengths above count characters: a non-ASCII key or iv has more bytes
        guard self.key.count == Algorithm(rawValue: cryptoFields.algorithm)?.keyLength else {
            throw "Invalid key size"
        }
        guard iv.utf8.count == iv.count else {
            throw "Invalid IV"
        }
    }

    func encrypt(text: String) throws -> String {
        let plain = Data(text.utf8)
        switch mode {
        case .gcm(let iv):
            let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: iv))
            return (box.ciphertext + box.tag).base64EncodedString()
        case .cbc(let iv):
            return try crypt(CCOperation(kCCEncrypt), plain, iv: iv).base64EncodedString()
        case .ecb:
            return try crypt(CCOperation(kCCEncrypt), plain, iv: nil).base64EncodedString()
        }
    }

    func decrypt(ciphertext: String) throws -> String {
        guard !ciphertext.isEmpty else {
            throw "Ciphertext is empty"
        }
        guard let data = Data(base64Encoded: ciphertext, options: .ignoreUnknownCharacters) else {
            throw "Invalid Base64 ciphertext"
        }
        let decrypted: Data
        switch mode {
        case .gcm(let iv):
            // the 16 byte tag follows the ciphertext
            guard data.count >= 16 else {
                throw "GCM authentication failed (check key or IV)"
            }
            do {
                let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: data.dropLast(16), tag: data.suffix(16))
                decrypted = try AES.GCM.open(box, using: SymmetricKey(data: key))
            } catch {
                throw "GCM authentication failed (check key or IV)"
            }
        case .cbc(let iv):
            decrypted = try crypt(CCOperation(kCCDecrypt), data, iv: iv)
        case .ecb:
            decrypted = try crypt(CCOperation(kCCDecrypt), data, iv: nil)
        }

        guard let decryptedString = String(data: decrypted, encoding: .utf8) else {
            throw "Decrypted data is not valid UTF-8 string (check key or IV)"
        }
        return decryptedString
    }

    /// CBC with an iv, ECB without
    private func crypt(_ operation: CCOperation, _ input: Data, iv: Data?) throws -> Data {
        var options = pkcs7 ? CCOptions(kCCOptionPKCS7Padding) : 0
        if iv == nil {
            options |= CCOptions(kCCOptionECBMode)
        }
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var written = 0
        let status = CCCrypt(
            operation, CCAlgorithm(kCCAlgorithmAES), options,
            [UInt8](key), key.count, iv.map { [UInt8]($0) },
            [UInt8](input), input.count,
            &output, output.count, &written
        )
        switch Int(status) {
        case kCCSuccess:
            return Data(output.prefix(written))
        case kCCAlignmentError:
            throw "Ciphertext length invalid (data padding required)"
        case kCCDecodeError:
            throw "AES decryption failed (check key or IV)"
        default:
            throw "AES failed: \(status)"
        }
    }
}
