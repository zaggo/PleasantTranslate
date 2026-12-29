//
//  EbmlReader.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 29.12.26.
//
//  Copyright © 2026 Pleasant Software, Freiburg
//
//  This file is part of PleasantTranslate.
//
//  PleasantTranslate is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  any later version.
//
//  PleasantTranslate is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with PleasantTranslate. If not, see <http://www.gnu.org/licenses/>.
//

import Foundation

struct EbmlElementHeader {
    let id: UInt32
    let dataOffset: UInt64
    let dataSize: UInt64?
    var endOffset: UInt64? {
        dataSize.map { dataOffset + $0 }
    }
}

final class EbmlReader {
    let fileSize: UInt64

    private let fileHandle: FileHandle
    private let bufferSize = 65_536
    private var buffer = Data()
    private var bufferStartOffset: UInt64 = 0

    init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        self.fileHandle = handle
        self.fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
    }

    deinit {
        try? fileHandle.close()
    }

    func readHeader(at offset: UInt64) throws -> EbmlElementHeader {
        let (idValue, idLength) = try readVint(at: offset, maskLeadingBit: false)
        guard idLength <= 4, idValue <= UInt64(UInt32.max) else {
            throw MkvReaderError.invalidVint
        }
        let sizeOffset = offset + UInt64(idLength)
        let (sizeValue, sizeLength) = try readVint(at: sizeOffset, maskLeadingBit: true)
        let dataOffset = sizeOffset + UInt64(sizeLength)

        let allOnes = (UInt64(1) << (7 * sizeLength)) - 1
        let dataSize: UInt64? = (sizeValue == allOnes) ? nil : sizeValue

        return EbmlElementHeader(
            id: UInt32(idValue),
            dataOffset: dataOffset,
            dataSize: dataSize
        )
    }

    func readVint(at offset: UInt64, maskLeadingBit: Bool) throws -> (value: UInt64, length: Int) {
        let firstByte = try readByte(at: offset)
        let leadingZeros = firstByte.leadingZeroBitCount
        let length = leadingZeros + 1
        guard length >= 1, length <= 8 else {
            throw MkvReaderError.invalidVint
        }

        let bytes = try readSlice(at: offset, length: length)
        var value: UInt64
        if maskLeadingBit {
            let mask: UInt8 = 0xFF >> length
            value = UInt64(firstByte & mask)
        } else {
            value = UInt64(firstByte)
        }

        for index in bytes.indices.dropFirst() {
            value = (value << 8) | UInt64(bytes[index])
        }

        return (value, length)
    }

    func readSignedVint(at offset: UInt64) throws -> (value: Int64, length: Int) {
        let (unsignedValue, length) = try readVint(at: offset, maskLeadingBit: true)
        let bias = (Int64(1) << (7 * length - 1)) - 1
        return (Int64(unsignedValue) - bias, length)
    }

    func readUInt(at offset: UInt64, length: Int) throws -> UInt64 {
        guard length >= 0, length <= 8 else {
            throw MkvReaderError.invalidVint
        }
        if length == 0 {
            return 0
        }
        let bytes = try readSlice(at: offset, length: length)
        var value: UInt64 = 0
        for byte in bytes {
            value = (value << 8) | UInt64(byte)
        }
        return value
    }

    func readString(at offset: UInt64, length: Int) throws -> String {
        let data = try readData(at: offset, length: length)
        // Matroska strings may be null-padded at the end.
        var endIndex = data.endIndex
        while endIndex > data.startIndex && data[data.index(before: endIndex)] == 0 {
            endIndex = data.index(before: endIndex)
        }
        let trimmed = data[data.startIndex..<endIndex]
        return String(data: trimmed, encoding: .utf8)
            ?? String(data: trimmed, encoding: .ascii)
            ?? ""
    }

    func readData(at offset: UInt64, length: Int) throws -> Data {
        guard length >= 0 else {
            throw MkvReaderError.invalidVint
        }
        if length == 0 {
            return Data()
        }
        let end = offset + UInt64(length)
        guard end <= fileSize else {
            throw MkvReaderError.unexpectedEOF
        }

        if length > bufferSize {
            try fileHandle.seek(toOffset: offset)
            guard let data = try fileHandle.read(upToCount: length), data.count == length else {
                throw MkvReaderError.unexpectedEOF
            }
            return data
        }

        let slice = try readSlice(at: offset, length: length)
        return Data(slice)
    }

    // MARK: - Buffered I/O

    private func readByte(at offset: UInt64) throws -> UInt8 {
        let slice = try readSlice(at: offset, length: 1)
        return slice[slice.startIndex]
    }

    private func readSlice(at offset: UInt64, length: Int) throws -> Data.SubSequence {
        let requestedEnd = offset + UInt64(length)
        guard requestedEnd <= fileSize else {
            throw MkvReaderError.unexpectedEOF
        }

        let bufferEnd = bufferStartOffset + UInt64(buffer.count)
        if offset < bufferStartOffset || requestedEnd > bufferEnd {
            try fillBuffer(at: offset)
        }

        let localStart = buffer.startIndex + Int(offset - bufferStartOffset)
        let localEnd = localStart + length
        guard localEnd <= buffer.endIndex else {
            throw MkvReaderError.unexpectedEOF
        }
        return buffer[localStart..<localEnd]
    }

    private func fillBuffer(at offset: UInt64) throws {
        try fileHandle.seek(toOffset: offset)
        let data = try fileHandle.read(upToCount: bufferSize) ?? Data()
        buffer = data
        bufferStartOffset = offset
    }
}
