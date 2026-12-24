//! iced's keyboard and mouse to CEF's: Windows virtual-key codes (what
//! Chromium reads for `keyCode`), XKB keycodes (for `code`), event flags.

use crate::engine::{KeyInput, KeyKind};
use iced::keyboard::key::{Code, Named, Physical};
use iced::keyboard::{Key, Modifiers};

pub const SHIFT: u32 = 1 << 1;
pub const CONTROL: u32 = 1 << 2;
pub const ALT: u32 = 1 << 3;
pub const LEFT_BUTTON: u32 = 1 << 4;
pub const MIDDLE_BUTTON: u32 = 1 << 5;
pub const RIGHT_BUTTON: u32 = 1 << 6;
pub const COMMAND: u32 = 1 << 7;
pub const KEY_PAD: u32 = 1 << 9;

pub fn flags(m: Modifiers) -> u32 {
    let mut f = 0;
    if m.shift() {
        f |= SHIFT;
    }
    if m.control() {
        f |= CONTROL;
    }
    if m.alt() {
        f |= ALT;
    }
    if m.logo() {
        f |= COMMAND;
    }
    f
}

fn named_vk(n: Named) -> Option<i32> {
    use Named::*;
    Some(match n {
        Backspace => 0x08,
        Tab => 0x09,
        Enter => 0x0D,
        Shift => 0x10,
        Control => 0x11,
        Alt | AltGraph => 0x12,
        Pause => 0x13,
        CapsLock => 0x14,
        Escape => 0x1B,
        Space => 0x20,
        PageUp => 0x21,
        PageDown => 0x22,
        End => 0x23,
        Home => 0x24,
        ArrowLeft => 0x25,
        ArrowUp => 0x26,
        ArrowRight => 0x27,
        ArrowDown => 0x28,
        PrintScreen => 0x2C,
        Insert => 0x2D,
        Delete => 0x2E,
        Meta | Super => 0x5B,
        ContextMenu => 0x5D,
        F1 => 0x70,
        F2 => 0x71,
        F3 => 0x72,
        F4 => 0x73,
        F5 => 0x74,
        F6 => 0x75,
        F7 => 0x76,
        F8 => 0x77,
        F9 => 0x78,
        F10 => 0x79,
        F11 => 0x7A,
        F12 => 0x7B,
        NumLock => 0x90,
        ScrollLock => 0x91,
        _ => return None,
    })
}

fn code_vk(c: Code) -> Option<i32> {
    use Code::*;
    Some(match c {
        Semicolon => 0xBA,
        Equal => 0xBB,
        Comma => 0xBC,
        Minus => 0xBD,
        Period => 0xBE,
        Slash => 0xBF,
        Backquote => 0xC0,
        BracketLeft => 0xDB,
        Backslash => 0xDC,
        BracketRight => 0xDD,
        Quote => 0xDE,
        IntlBackslash => 0xE2,
        Numpad0 => 0x60,
        Numpad1 => 0x61,
        Numpad2 => 0x62,
        Numpad3 => 0x63,
        Numpad4 => 0x64,
        Numpad5 => 0x65,
        Numpad6 => 0x66,
        Numpad7 => 0x67,
        Numpad8 => 0x68,
        Numpad9 => 0x69,
        NumpadMultiply => 0x6A,
        NumpadAdd => 0x6B,
        NumpadSubtract => 0x6D,
        NumpadDecimal => 0x6E,
        NumpadDivide => 0x6F,
        NumpadEnter => 0x0D,
        _ => return None,
    })
}

/// the Linux (evdev) code of a key, plus 8: the XKB keycode
fn xkb(c: Code) -> i32 {
    use Code::*;
    let evdev = match c {
        Escape => 1,
        Digit1 => 2,
        Digit2 => 3,
        Digit3 => 4,
        Digit4 => 5,
        Digit5 => 6,
        Digit6 => 7,
        Digit7 => 8,
        Digit8 => 9,
        Digit9 => 10,
        Digit0 => 11,
        Minus => 12,
        Equal => 13,
        Backspace => 14,
        Tab => 15,
        KeyQ => 16,
        KeyW => 17,
        KeyE => 18,
        KeyR => 19,
        KeyT => 20,
        KeyY => 21,
        KeyU => 22,
        KeyI => 23,
        KeyO => 24,
        KeyP => 25,
        BracketLeft => 26,
        BracketRight => 27,
        Enter => 28,
        ControlLeft => 29,
        KeyA => 30,
        KeyS => 31,
        KeyD => 32,
        KeyF => 33,
        KeyG => 34,
        KeyH => 35,
        KeyJ => 36,
        KeyK => 37,
        KeyL => 38,
        Semicolon => 39,
        Quote => 40,
        Backquote => 41,
        ShiftLeft => 42,
        Backslash => 43,
        KeyZ => 44,
        KeyX => 45,
        KeyC => 46,
        KeyV => 47,
        KeyB => 48,
        KeyN => 49,
        KeyM => 50,
        Comma => 51,
        Period => 52,
        Slash => 53,
        ShiftRight => 54,
        NumpadMultiply => 55,
        AltLeft => 56,
        Space => 57,
        CapsLock => 58,
        F1 => 59,
        F2 => 60,
        F3 => 61,
        F4 => 62,
        F5 => 63,
        F6 => 64,
        F7 => 65,
        F8 => 66,
        F9 => 67,
        F10 => 68,
        NumLock => 69,
        ScrollLock => 70,
        Numpad7 => 71,
        Numpad8 => 72,
        Numpad9 => 73,
        NumpadSubtract => 74,
        Numpad4 => 75,
        Numpad5 => 76,
        Numpad6 => 77,
        NumpadAdd => 78,
        Numpad1 => 79,
        Numpad2 => 80,
        Numpad3 => 81,
        Numpad0 => 82,
        NumpadDecimal => 83,
        IntlBackslash => 86,
        F11 => 87,
        F12 => 88,
        NumpadEnter => 96,
        ControlRight => 97,
        NumpadDivide => 98,
        AltRight => 100,
        Home => 102,
        ArrowUp => 103,
        PageUp => 104,
        ArrowLeft => 105,
        ArrowRight => 106,
        End => 107,
        ArrowDown => 108,
        PageDown => 109,
        Insert => 110,
        Delete => 111,
        SuperLeft => 125,
        SuperRight => 126,
        ContextMenu => 127,
        _ => return 0,
    };
    evdev + 8
}

fn vk(key: &Key, physical: Physical) -> i32 {
    if let Physical::Code(c) = physical
        && let Some(v) = code_vk(c)
    {
        return v;
    }
    match key {
        Key::Named(n) => named_vk(*n).unwrap_or(0),
        Key::Character(s) => match s.chars().next().map(|c| c.to_ascii_uppercase()) {
            Some(c @ ('A'..='Z' | '0'..='9')) => c as i32,
            _ => match physical {
                Physical::Code(c) => code_vk(c).unwrap_or(0),
                Physical::Unidentified(_) => 0,
            },
        },
        Key::Unidentified => 0,
    }
}

fn is_keypad(physical: Physical) -> bool {
    matches!(physical, Physical::Code(c) if format!("{c:?}").starts_with("Numpad"))
}

/// what CEF needs for a key going down: the key itself, then the
/// characters it types (none while Control or Alt is held, those are
/// shortcuts, except AltGr which types)
pub fn press(key: &Key, physical: Physical, mods: Modifiers, text: Option<&str>, repeat: bool) -> Vec<KeyInput> {
    let mut flags = flags(mods);
    if is_keypad(physical) {
        flags |= KEY_PAD;
    }
    if repeat {
        flags |= 1 << 13;
    }
    let native = match physical {
        Physical::Code(c) => xkb(c),
        Physical::Unidentified(_) => 0,
    };
    let windows_code = vk(key, physical);
    let mut out = vec![KeyInput { kind: KeyKind::RawDown, mods: flags, windows_code, native_code: native, character: 0, unmodified: 0 }];

    let shortcut = (mods.control() || mods.logo()) || (mods.alt() && !matches!(key, Key::Named(Named::AltGraph)));
    let typed: Option<String> = match key {
        Key::Named(Named::Enter) => Some("\r".into()),
        _ if shortcut => None,
        _ => text.filter(|t| t.chars().all(|c| !c.is_control())).map(str::to_owned),
    };
    if let Some(t) = typed {
        for unit in t.encode_utf16() {
            out.push(KeyInput {
                kind: KeyKind::Char,
                mods: flags,
                windows_code: i32::from(unit),
                native_code: native,
                character: unit,
                unmodified: unit,
            });
        }
    }
    out
}

pub fn release(key: &Key, physical: Physical, mods: Modifiers) -> KeyInput {
    let native = match physical {
        Physical::Code(c) => xkb(c),
        Physical::Unidentified(_) => 0,
    };
    KeyInput { kind: KeyKind::Up, mods: flags(mods), windows_code: vk(key, physical), native_code: native, character: 0, unmodified: 0 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn letters_type_and_shortcuts_do_not() {
        let a = Key::Character("a".into());
        let got = press(&a, Physical::Code(Code::KeyA), Modifiers::empty(), Some("a"), false);
        assert_eq!(got.len(), 2);
        assert_eq!(got[0].windows_code, 0x41);
        assert_eq!(got[0].native_code, 38);
        assert_eq!(got[1].kind, KeyKind::Char);
        assert_eq!(got[1].character, u16::from(b'a'));

        let ctrl_a = press(&a, Physical::Code(Code::KeyA), Modifiers::CTRL, Some("\u{1}"), false);
        assert_eq!(ctrl_a.len(), 1);
        assert_eq!(ctrl_a[0].mods, CONTROL);
    }

    #[test]
    fn named_keys_punctuation_and_wide_characters() {
        let enter = press(&Key::Named(Named::Enter), Physical::Code(Code::Enter), Modifiers::empty(), Some("\r"), false);
        assert_eq!(enter[0].windows_code, 0x0D);
        assert_eq!(enter[1].character, 13);

        let left = press(&Key::Named(Named::ArrowLeft), Physical::Code(Code::ArrowLeft), Modifiers::SHIFT, None, true);
        assert_eq!(left.len(), 1);
        assert_eq!(left[0].windows_code, 0x25);
        assert_eq!(left[0].mods & SHIFT, SHIFT);

        let comma = press(&Key::Character(",".into()), Physical::Code(Code::Comma), Modifiers::empty(), Some(","), false);
        assert_eq!(comma[0].windows_code, 0xBC);

        let emoji = press(
            &Key::Character("😀".into()),
            Physical::Unidentified(iced::keyboard::key::NativeCode::Unidentified),
            Modifiers::empty(),
            Some("😀"),
            false,
        );
        assert_eq!(emoji.len(), 3);
    }
}
