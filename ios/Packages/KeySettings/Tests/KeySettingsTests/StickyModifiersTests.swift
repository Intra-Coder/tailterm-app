import KeySettings
import Testing

@Test func modifiersToggleIndependentlyAndApplyOnce() {
    var keys = StickyModifiers()
    let ctrl = keys.press(.ctrl)
    #expect(ctrl == nil)
    #expect(keys.ctrl && !keys.alt)
    let alt = keys.press(.alt)
    #expect(alt == nil)
    #expect(keys.ctrl && keys.alt)
    let both = keys
    let first = keys.press(.up)
    #expect(first == .send(.up, both))
    #expect(!keys.ctrl && !keys.alt)
    let second = keys.press(.tab)
    #expect(second == .send(.tab, StickyModifiers()))

    _ = keys.press(.alt)
    _ = keys.press(.ctrl)
    _ = keys.press(.alt)
    #expect(keys.ctrl && !keys.alt)
    let keyboard = keys.take()
    #expect(keyboard.ctrl && !keyboard.alt)
    #expect(!keys.ctrl && !keys.alt)
    _ = keys.press(.ctrl)
    _ = keys.press(.alt)
    _ = keys.press(.ctrl)
    #expect(!keys.ctrl && keys.alt)
    _ = keys.press(.alt)
    #expect(!keys.ctrl && !keys.alt)
}

@Test func pasteOnlyRequestsPasteAndClearsBothModifiers() {
    var keys = StickyModifiers()
    _ = keys.press(.ctrl)
    _ = keys.press(.alt)
    let intent = keys.press(.paste)
    #expect(intent == .paste)
    #expect(!keys.ctrl && !keys.alt)
    let next = keys.press(.escape)
    #expect(next == .send(.escape, StickyModifiers()))
}
