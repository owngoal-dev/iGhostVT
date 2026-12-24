import Foundation
import IOSurface

/// A tab left before its text was drawn must have no picture in the overview, or its card stays empty. A frame with
/// anything on it must keep its picture, which has the colors that the text preview does not.
let cell = (width: 16, height: 36)
let size = (width: 1400, height: 840)
var failures = 0

@MainActor
func check(_ frame: IOSurface, isBlank: Bool, _ what: String) {
    let passed = frame.isBlank(cellWidth: cell.width, cellHeight: cell.height) == isBlank
    failures += passed ? 0 : 1
    print("blank-frame: \(passed ? "ok" : "FAILED") \(what)")
}

@MainActor
func frame(_ background: UInt32) -> IOSurface {
    let surface = IOSurface(properties: [
        .width: size.width, .height: size.height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241,
    ])!
    fill(surface, 0 ..< size.width, 0 ..< size.height, background)
    return surface
}

func fill(_ surface: IOSurface, _ columns: Range<Int>, _ rows: Range<Int>, _ color: UInt32) {
    surface.lock(options: [], seed: nil)
    defer { surface.unlock(options: [], seed: nil) }
    for y in rows {
        let row = (surface.baseAddress + y * surface.bytesPerRow).assumingMemoryBound(to: UInt32.self)
        for x in columns {
            row[x] = color
        }
    }
}

for (name, background, ink) in [
    ("dark", 0xFF10_1418, 0xFFE0_E0E0), ("light", 0xFFFF_FFFF, 0xFF20_2020), ("see-through", 0, 0xFFE0_E0E0),
    ("half see-through", 0x8008_0A0C, 0xFFE0_E0E0),
] as [(String, UInt32, UInt32)] {
    func drawn(_ draw: (IOSurface) -> Void) -> IOSurface {
        let surface = frame(background)
        draw(surface)
        return surface
    }
    let left = 320 ..< 320 + cell.width, top = 108 ..< 108 + cell.height
    let smooth: UInt32 = 0xFF80_8080

    check(frame(background), isBlank: true, "\(name): nothing")
    check(drawn { fill($0, left, top, ink) }, isBlank: true, "\(name): a block cursor")
    check(drawn { fill($0, 320 ..< 322, top, ink) }, isBlank: true, "\(name): a bar cursor")
    check(drawn {
        fill($0, left, top, ink)
        fill($0, 322 ..< 334, 110 ..< 142, background)
    }, isBlank: true, "\(name): the outline of a cursor without the keyboard")

    check(drawn {
        fill($0, 324 ..< 332, 116 ..< 136, ink)
        fill($0, 332 ..< 333, 116 ..< 136, smooth)
    }, isBlank: false, "\(name): one letter")
    check(drawn {
        fill($0, 324 ..< 332, 124 ..< 126, ink)
        fill($0, 336 ..< 352, top, ink)
    }, isBlank: false, "\(name): a dash and a cursor")
    check(drawn {
        fill($0, 324 ..< 326, 116 ..< 118, ink)
        fill($0, 324 ..< 326, 800 ..< 802, ink)
    }, isBlank: false, "\(name): two dots far apart")
    check(drawn { fill($0, 0 ..< size.width, 792 ..< size.height, 0xFF20_40C0) }, isBlank: false, "\(name): a status line to the edge")
    check(drawn { fill($0, 0 ..< size.width, 792 ..< 828, 0xFF20_40C0) }, isBlank: false, "\(name): a status line above the edge")
    check(drawn { fill($0, 4 ..< 90, 838 ..< 840, ink) }, isBlank: false, "\(name): something on the last row")

    let cursor = drawn { fill($0, left, top, ink) }
    if cursor.isBlank(cellWidth: 0, cellHeight: 0) {
        failures += 1
        print("blank-frame: FAILED \(name): a cursor when the size of a cell is not known")
    }
}

guard failures == 0 else {
    print("blank-frame: \(failures) failed")
    exit(1)
}
print("blank-frame: all checks passed")
