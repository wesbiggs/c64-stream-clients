import XCTest
@testable import C64Link

final class PictureTests: XCTestCase {
    private func packet(_ number: Int, picture: Int, line: Int, last: Bool = false, color: UInt8) -> [UInt8] {
        let l = line | (last ? 0x8000 : 0)
        return [number & 255, number >> 8, picture & 255, picture >> 8, l & 255, l >> 8, 128, 1, 4, 4, 0, 0].map(UInt8.init)
            + [UInt8](repeating: color, count: 768)
    }

    private func send(_ to: PictureAssembler, _ picture: Int, height: Int = 240, color: UInt8, without lost: Set<Int> = []) {
        for line in stride(from: 0, to: height, by: 4) where !lost.contains(line) {
            packet(0, picture: picture, line: line, last: line + 4 == height, color: color).withUnsafeBytes { XCTAssertTrue(to.add($0)) }
        }
    }

    func testWholePicturesAndPixelOrder() {
        var got: [Picture] = []
        let a = PictureAssembler { got.append($0) }
        send(a, 1, color: 0x21)
        send(a, 2, height: 272, color: 0x43)
        XCTAssertEqual(got.map(\.height), [240, 272])
        XCTAssertEqual(got[0].pixels.count, 384 * 240)
        XCTAssertEqual(Array(got[0].pixels[..<4]), [1, 2, 1, 2]) // the left pixel is in the low half
        XCTAssertTrue(got[1].isPAL)
    }

    func testLostPacketsKeepThePictureBefore() {
        var got: [Picture] = []
        let a = PictureAssembler { got.append($0) }
        send(a, 1, color: 0x11)
        send(a, 2, color: 0x22, without: [40])
        XCTAssertEqual(got[1].pixels[39 * 384], 2)
        XCTAssertEqual(got[1].pixels[40 * 384], 1)
        send(a, 3, color: 0x33, without: [236]) // the last one: shown when the next picture begins
        XCTAssertEqual(got.count, 2)
        send(a, 4, color: 0x44)
        XCTAssertEqual(got.count, 4)
        XCTAssertEqual(got[2].pixels[0], 3)
    }

    func testLatePacketsAndARestartedStream() {
        var got: [Picture] = []
        let a = PictureAssembler { got.append($0) }
        send(a, 500, color: 0x55)
        packet(0, picture: 499, line: 0, color: 0x11).withUnsafeBytes { _ = a.add($0) }
        send(a, 501, color: 0x66, without: [0])
        XCTAssertEqual(got.last!.pixels[0], 5)
        send(a, 0, color: 0x77)
        XCTAssertEqual(got.last!.pixels[0], 7)
    }

    func testOtherPacketsAreRefused() {
        let a = PictureAssembler { _ in XCTFail() }
        var bad = packet(0, picture: 1, line: 400, color: 0)
        bad.withUnsafeBytes { XCTAssertFalse(a.add($0)) }
        bad = packet(0, picture: 1, line: 0, color: 0) + [0]
        bad.withUnsafeBytes { XCTAssertFalse(a.add($0)) }
    }
}

final class GeometryTests: XCTestCase {
    /// What the firmware makes of a report (LightPen_TouchDefault and LightPen_TouchToPen), as a pixel of the screen.
    private func firmware(_ to: (x: UInt16, y: UInt16), pal: Bool) -> (x: Double, y: Double) {
        let right = pal ? 198.0 : 206, top = pal ? 16.0 : 22, bottom = pal ? 299.0 : 262
        let penX = -6 + (Double(to.x) * (right + 6) / 65535).rounded()
        let line = top + (Double(to.y) * (bottom - top) / 65535).rounded()
        return ((penX - 12) * 2, line - 51)
    }

    func testATouchLandsUnderTheFinger() {
        for pal in [false, true] {
            let whole = PictureGeometry(isPAL: pal, showsBorders: true)
            for (x, y) in [(0, 0), (319, 199), (160, 100), (77, 13)] {
                let to = whole.teensyROM(x: Double(32 + x), y: Double(whole.screenTop + y))
                let got = firmware(to, pal: pal)
                XCTAssertEqual(got.x, Double(x), accuracy: 1.01, "pal \(pal)")
                XCTAssertEqual(got.y, Double(y), accuracy: 0.51, "pal \(pal)")
            }
        }
    }

    func testWithoutBorders() {
        let g = PictureGeometry(isPAL: false, showsBorders: false)
        XCTAssertEqual(g.pixel(atX: 0, y: 0).x, 24)
        XCTAssertEqual(g.pixel(atX: 0, y: 0).y, 12)
        XCTAssertEqual(g.pixel(atX: 2, y: 1).x, 360)
        XCTAssertTrue(g.screen(x: 32, y: 20) == (0, 0))
        XCTAssertTrue(g.screen(x: 0, y: 239) == (0, 199))
    }
}

final class SoundTests: XCTestCase {
    private func packet(_ number: Int, _ value: Int16) -> [UInt8] {
        let v = UInt16(bitPattern: value)
        return [UInt8(number & 255), UInt8(number >> 8 & 255)] + (0 ..< 384).flatMap { _ in [UInt8(v & 255), UInt8(v >> 8)] }
    }

    /// `speed`: of the C64's clock against the sound card's. Returns the most and the least that waited after `settled` seconds.
    private func play(_ buffer: SoundBuffer, seconds: Int, speed: Double, settled: Int) -> (min: Double, max: Double, silent: Int) {
        var left = [Float](repeating: 0, count: 480), right = left
        var number = 0, due = 0.0, low = 9.0, high = 0.0, silent = 0
        for tick in 0 ..< seconds * 100 {
            due += 479.4 * speed / 192
            while due >= 1 {
                packet(number, 16384).withUnsafeBytes { XCTAssertTrue(buffer.add($0)) }
                number = (number + 1) & 0xFFFF
                due -= 1
            }
            buffer.take(into: &left, &right, count: 480, rate: 48000)
            if tick > settled * 100 {
                low = min(low, buffer.waiting)
                high = max(high, buffer.waiting)
                if left.contains(where: { $0 < 0.49 }) { silent += 1 }
            }
        }
        return (low, high, silent)
    }

    func testFollowsBothClocks() {
        for speed in [0.998, 1, 1.0015] {
            let r = play(SoundBuffer(), seconds: 40, speed: speed, settled: 10)
            XCTAssertEqual(r.silent, 0, "\(speed)")
            XCTAssertLessThan(r.max, 0.08, "\(speed)")
        }
    }

    func testAfterAPauseItIsNotLate() {
        let b = SoundBuffer()
        for n in 0 ..< 120 { packet(n, 100).withUnsafeBytes { _ = b.add($0) } } // half a second at once
        var l = [Float](repeating: 0, count: 480), r = l
        b.take(into: &l, &r, count: 480, rate: 48000)
        XCTAssertLessThan(b.waiting, 0.06)
    }

    func testLostPacketsLeaveRoom() {
        let b = SoundBuffer()
        for n in [0, 1, 4] { packet(n, 100).withUnsafeBytes { _ = b.add($0) } }
        XCTAssertEqual(b.waiting, 5 * 192 / 47940, accuracy: 0.0001)
        packet(3, 100).withUnsafeBytes { _ = b.add($0) } // overtaken
        XCTAssertEqual(b.waiting, 5 * 192 / 47940, accuracy: 0.0001)
    }
}

final class InputTests: XCTestCase {
    private func merged(_ actions: [InputAction]) -> [InputAction] {
        var queue: [InputAction] = []
        for a in actions { InputLink.add(a, to: &queue) }
        return queue
    }

    func testTouchesMergeButKeepTheirEnds() {
        XCTAssertEqual(merged([.touch(down: true, x: 1, y: 1), .touch(down: true, x: 2, y: 2), .touch(down: true, x: 3, y: 3),
                               .touch(down: false, x: 3, y: 3), .touch(down: true, x: 9, y: 9)]),
                       [.touch(down: true, x: 1, y: 1), .touch(down: true, x: 3, y: 3), .touch(down: false, x: 3, y: 3), .touch(down: true, x: 9, y: 9)])
    }

    func testMovesAddUpAroundButtons() {
        XCTAssertEqual(merged([.move(dx: 1, dy: 2), .move(dx: 3, dy: 4), .button(.left, down: true), .move(dx: 1, dy: 1)]),
                       [.move(dx: 4, dy: 6), .button(.left, down: true), .move(dx: 1, dy: 1)])
    }

    func testPointerPath() {
        let steps = UltimateLink.path(319, -199)!["path"] as! [[Int]]
        XCTAssertEqual(steps.map { $0[0] }.reduce(0, +), 319)
        XCTAssertEqual(steps.map { $0[1] }.reduce(0, +), -199)
        XCTAssertTrue(steps.allSatisfy { abs($0[0]) <= 127 && abs($0[1]) <= 127 })
        XCTAssertNil(UltimateLink.path(0, 0))
    }

    func testKeys() {
        XCTAssertTrue(C64Key.forCharacter("a")! == (.a, false))
        XCTAssertTrue(C64Key.forCharacter("A")! == (.a, true))
        XCTAssertTrue(C64Key.forCharacter("\"")! == (.n2, true))
        XCTAssertNil(C64Key.forCharacter("é"))
        // Every printable character of BASIC gives its own code through the KERNAL. PETSCII has the letters swapped.
        for code in UInt8(32) ... 95 where code != 92 && code != 94 && code != 95 {
            let typed = Character(UnicodeScalar(code)).lowercased().first!
            let (key, shift) = C64Key.forCharacter(typed)!
            XCTAssertEqual(key.petscii(with: shift ? [.leftShift] : []), code)
        }
        XCTAssertNil(C64Key.runStop.petscii(with: []))
        XCTAssertEqual(C64Key.f1.petscii(with: [.rightShift]), 0x89)
        XCTAssertEqual(C64Key.n1.petscii(with: [.commodore]), 0x81)
        XCTAssertEqual(C64Key.n2.petscii(with: [.ctrl]), 0x05)
    }

    func testKernalTyperWaitsForRoom() throws {
        var memory = [UInt8](repeating: 0, count: 65536), reads = 0
        memory[0xC6] = 10
        let typer = KernalTyper(read: { a, n in
            reads += 1
            if reads == 3 { memory[0xC6] = 9 }
            return Array(memory[Int(a) ..< Int(a) + n])
        }, write: { a, b in memory.replaceSubrange(Int(a) ..< Int(a) + b.count, with: b) })
        try typer.type(65)
        XCTAssertEqual(memory[0x277 + 9], 65)
        XCTAssertEqual(memory[0xC6], 10)
    }
}

final class TrackpadTests: XCTestCase {
    func testTapClicksAndDoesNotMove() {
        var t = Trackpad()
        XCTAssertEqual(t.down(time: 0, x: 10, y: 10), [])
        XCTAssertEqual(t.move(x: 11, y: 10), [])
        XCTAssertEqual(t.up(time: 0.1), [.button(.left, down: true), .button(.left, down: false)])
    }

    func testTwoFingersAreTheRightButton() {
        var t = Trackpad()
        _ = t.down(time: 0, x: 10, y: 10) + t.down(time: 0.02, x: 50, y: 50)
        XCTAssertEqual(t.up(time: 0.1), [.button(.right, down: true), .button(.right, down: false)])
    }

    func testMoveThenDrag() {
        var t = Trackpad()
        _ = t.down(time: 0, x: 0, y: 0)
        XCTAssertEqual(t.move(x: 20, y: 0), [.move(dx: 20, dy: 0)])
        XCTAssertEqual(t.up(time: 0.2), [])
        _ = t.down(time: 1, x: 0, y: 0)
        _ = t.up(time: 1.1)
        XCTAssertEqual(t.down(time: 1.2, x: 0, y: 0), [.button(.left, down: true)])
        XCTAssertEqual(t.move(x: 0, y: 9), [.move(dx: 0, dy: 9)])
        XCTAssertEqual(t.up(time: 3), [.button(.left, down: false)])
    }

    func testSavedDevicesOfAnUnknownKindStayUsable() throws {
        let saved = #"[{"id":"6F1E5B0C-3C64-4C1E-9B0E-0C6464646464","name":"C64","address":"c64.local","kind":"older","password":""}]"#
        XCTAssertEqual(try JSONDecoder().decode([Device].self, from: Data(saved.utf8)).first?.kind, .teensyROM)
        let ultimate = Device(name: "U", address: "u64.local", kind: .ultimate)
        XCTAssertEqual(try JSONDecoder().decode(Device.self, from: JSONEncoder().encode(ultimate)), ultimate)
    }
}
