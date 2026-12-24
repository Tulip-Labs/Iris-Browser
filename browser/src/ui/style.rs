//! Iris's look: light and airy, greys and hairlines, one accent (purple
//! unless chosen otherwise), soft pastels for containers.

use crate::query::Space;
use crate::settings::{Containers, parse_hex};
use iced::widget::{button, container, pick_list, text_input, toggler};
use iced::{Background, Border, Color, Degrees, Font, Shadow, Vector, border, gradient};

pub const FONT: Font = Font::with_name("Space Grotesk");
pub const BOLD: Font = Font { weight: iced::font::Weight::Semibold, ..FONT };

pub const TEXT: Color = rgb(0x27, 0x27, 0x2a);
pub const SOFT: Color = rgb(0x6b, 0x6b, 0x76);
pub const FAINT: Color = rgb(0xa1, 0xa1, 0xaa);
pub const HAIRLINE: Color = Color { r: 0.06, g: 0.06, b: 0.12, a: 0.09 };
pub const SURFACE: Color = Color { r: 1.0, g: 1.0, b: 1.0, a: 0.78 };
pub const SURFACE_SOLID: Color = Color::WHITE;
pub const HOVER: Color = Color { r: 0.06, g: 0.06, b: 0.12, a: 0.045 };
pub const PRIVATE: Color = rgb(0x6d, 0x6a, 0x8e);
pub const NEUTRAL_TAG: Color = Color { r: 0.06, g: 0.06, b: 0.12, a: 0.055 };

pub const RADIUS: f32 = 12.0;

const fn rgb(r: u8, g: u8, b: u8) -> Color {
    Color { r: r as f32 / 255.0, g: g as f32 / 255.0, b: b as f32 / 255.0, a: 1.0 }
}

pub fn hex(s: &str) -> Option<Color> {
    parse_hex(s).map(|[r, g, b]| rgb(r, g, b))
}

pub fn mix(a: Color, b: Color, t: f32) -> Color {
    Color { r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t, a: a.a + (b.a - a.a) * t }
}

pub fn alpha(c: Color, a: f32) -> Color {
    Color { a, ..c }
}

#[derive(Debug, Clone, Copy)]
pub struct Look {
    pub accent: Color,
    pub accent_soft: Color,
}

impl Look {
    pub fn new(accent: &str) -> Look {
        let accent = hex(accent).unwrap_or(rgb(0x7c, 0x3a, 0xed));
        Look { accent, accent_soft: mix(accent, Color::WHITE, 0.88) }
    }
}

/// the colour of a container: its own for named ones, slate-violet for
/// private ones, none for the default session
pub fn space_color(space: &Space, containers: &Containers) -> Option<Color> {
    match space {
        Space::Default => None,
        Space::Named(slug) => Some(containers.get(slug).and_then(|c| hex(&c.color)).unwrap_or(SOFT)),
        Space::Private(_) => Some(PRIVATE),
    }
}

pub fn window(look: Look) -> container::Style {
    let bg = gradient::Linear::new(Degrees(160.0))
        .add_stop(0.0, rgb(0xf8, 0xf7, 0xfb))
        .add_stop(0.55, rgb(0xf4, 0xf4, 0xf7))
        .add_stop(1.0, mix(rgb(0xf3, 0xf3, 0xf6), look.accent, 0.035));
    container::Style { background: Some(Background::Gradient(bg.into())), text_color: Some(TEXT), ..Default::default() }
}

pub fn popover() -> container::Style {
    container::Style {
        background: Some(Color::WHITE.into()),
        border: Border { color: HAIRLINE, width: 1.0, radius: 14.0.into() },
        shadow: Shadow { color: Color { a: 0.12, ..Color::BLACK }, offset: Vector::new(0.0, 10.0), blur_radius: 36.0 },
        text_color: Some(TEXT),
        ..Default::default()
    }
}

/// the page's frame: a hairline around the page and a soft shadow
pub fn page_frame() -> container::Style {
    container::Style {
        background: Some(SURFACE_SOLID.into()),
        border: Border { color: HAIRLINE, width: 1.0, radius: RADIUS.into() },
        shadow: Shadow { color: Color { a: 0.07, ..Color::BLACK }, offset: Vector::new(0.0, 4.0), blur_radius: 24.0 },
        ..Default::default()
    }
}

pub fn scrim() -> container::Style {
    container::Style { background: Some(Color { a: 0.18, ..rgb(0x18, 0x18, 0x24) }.into()), ..Default::default() }
}

/// a borderless icon or text button that shows a soft fill on hover
pub fn ghost(_theme: &iced::Theme, status: button::Status) -> button::Style {
    let bg = match status {
        button::Status::Hovered => Some(HOVER.into()),
        button::Status::Pressed => Some(alpha(HOVER, 0.09).into()),
        _ => None,
    };
    button::Style { background: bg, text_color: SOFT, border: border::rounded(9), ..Default::default() }
}

pub fn ghost_active(look: Look) -> impl Fn(&iced::Theme, button::Status) -> button::Style {
    move |_t, status| button::Style {
        background: Some(match status {
            button::Status::Hovered | button::Status::Pressed => mix(look.accent_soft, look.accent, 0.08).into(),
            _ => look.accent_soft.into(),
        }),
        text_color: look.accent,
        border: border::rounded(9),
        ..Default::default()
    }
}

pub fn primary(look: Look) -> impl Fn(&iced::Theme, button::Status) -> button::Style {
    move |_t, status| button::Style {
        background: Some(match status {
            button::Status::Hovered => mix(look.accent, Color::BLACK, 0.08).into(),
            _ => look.accent.into(),
        }),
        text_color: Color::WHITE,
        border: border::rounded(10),
        ..Default::default()
    }
}

/// a tab in the strip or the sidebar
pub fn tab(active: bool) -> impl Fn(&iced::Theme, button::Status) -> button::Style {
    move |_t, status| {
        let hovered = matches!(status, button::Status::Hovered | button::Status::Pressed);
        button::Style {
            background: match (active, hovered) {
                (true, _) => Some(SURFACE.into()),
                (false, true) => Some(HOVER.into()),
                _ => None,
            },
            text_color: if active { TEXT } else { SOFT },
            border: Border { color: if active { HAIRLINE } else { Color::TRANSPARENT }, width: 1.0, radius: 10.0.into() },
            shadow: if active {
                Shadow { color: Color { a: 0.05, ..Color::BLACK }, offset: Vector::new(0.0, 1.0), blur_radius: 8.0 }
            } else {
                Shadow::default()
            },
            ..Default::default()
        }
    }
}

/// a row of a list (suggestions, menus): the selected one in the accent
pub fn row(look: Look, selected: bool) -> impl Fn(&iced::Theme, button::Status) -> button::Style {
    move |_t, status| button::Style {
        background: match (selected, status) {
            (true, _) => Some(look.accent_soft.into()),
            (false, button::Status::Hovered | button::Status::Pressed) => Some(HOVER.into()),
            _ => None,
        },
        text_color: TEXT,
        border: border::rounded(9),
        ..Default::default()
    }
}

/// the smart bar while reading: a floating pill
pub fn pill_bar(look: Look) -> impl Fn(&iced::Theme, button::Status) -> button::Style {
    move |_t, status| button::Style {
        background: Some(match status {
            button::Status::Hovered => Color::WHITE.into(),
            _ => SURFACE.into(),
        }),
        text_color: TEXT,
        border: Border {
            color: if matches!(status, button::Status::Hovered) { alpha(look.accent, 0.25) } else { HAIRLINE },
            width: 1.0,
            radius: 999.0.into(),
        },
        shadow: Shadow { color: Color { a: 0.05, ..Color::BLACK }, offset: Vector::new(0.0, 2.0), blur_radius: 12.0 },
        ..Default::default()
    }
}

/// the smart bar while typing
pub fn bar_input(look: Look) -> impl Fn(&iced::Theme, text_input::Status) -> text_input::Style {
    move |_t, _status| text_input::Style {
        background: Color::WHITE.into(),
        border: Border { color: alpha(look.accent, 0.45), width: 1.5, radius: 999.0.into() },
        icon: SOFT,
        placeholder: FAINT,
        value: TEXT,
        selection: alpha(look.accent, 0.22),
    }
}

pub fn field(look: Look) -> impl Fn(&iced::Theme, text_input::Status) -> text_input::Style {
    move |_t, status| text_input::Style {
        background: Color::WHITE.into(),
        border: Border {
            color: if matches!(status, text_input::Status::Focused { .. }) { alpha(look.accent, 0.5) } else { HAIRLINE },
            width: 1.0,
            radius: 10.0.into(),
        },
        icon: SOFT,
        placeholder: FAINT,
        value: TEXT,
        selection: alpha(look.accent, 0.22),
    }
}

/// `#tag`: a soft rounded pill with a neutral fill
pub fn tag_pill(look: Look, on: bool) -> impl Fn(&iced::Theme, button::Status) -> button::Style {
    move |_t, status| button::Style {
        background: Some(match (on, status) {
            (true, _) => look.accent_soft.into(),
            (false, button::Status::Hovered | button::Status::Pressed) => alpha(NEUTRAL_TAG, 0.1).into(),
            _ => NEUTRAL_TAG.into(),
        }),
        text_color: if on { look.accent } else { SOFT },
        border: Border { color: if on { alpha(look.accent, 0.3) } else { Color::TRANSPARENT }, width: 1.0, radius: 999.0.into() },
        ..Default::default()
    }
}

/// `@container`: a crisp squircle with a tinted fill (its accent bar is
/// drawn next to it)
pub fn space_chip(color: Option<Color>) -> container::Style {
    let c = color.unwrap_or(SOFT);
    container::Style {
        background: Some(mix(c, Color::WHITE, 0.86).into()),
        border: Border { color: alpha(c, 0.28), width: 1.0, radius: 6.0.into() },
        text_color: Some(mix(c, TEXT, 0.45)),
        ..Default::default()
    }
}

pub fn bar(color: Color) -> container::Style {
    container::Style { background: Some(color.into()), border: border::rounded(1), ..Default::default() }
}

pub fn card(_theme: &iced::Theme, status: button::Status) -> button::Style {
    let hovered = matches!(status, button::Status::Hovered | button::Status::Pressed);
    button::Style {
        background: Some(if hovered { Color::WHITE.into() } else { SURFACE.into() }),
        text_color: TEXT,
        border: Border { color: HAIRLINE, width: 1.0, radius: 12.0.into() },
        shadow: Shadow {
            color: Color { a: if hovered { 0.08 } else { 0.04 }, ..Color::BLACK },
            offset: Vector::new(0.0, if hovered { 6.0 } else { 2.0 }),
            blur_radius: if hovered { 22.0 } else { 10.0 },
        },
        ..Default::default()
    }
}

pub fn swatch(color: Color, on: bool) -> impl Fn(&iced::Theme, button::Status) -> button::Style {
    move |_t, status| button::Style {
        background: Some(color.into()),
        border: Border {
            color: if on {
                TEXT
            } else if matches!(status, button::Status::Hovered) {
                alpha(TEXT, 0.4)
            } else {
                Color::TRANSPARENT
            },
            width: 2.0,
            radius: 999.0.into(),
        },
        ..Default::default()
    }
}

pub fn switch(look: Look) -> impl Fn(&iced::Theme, toggler::Status) -> toggler::Style {
    move |_t, status| {
        let on = matches!(status, toggler::Status::Active { is_toggled: true } | toggler::Status::Hovered { is_toggled: true });
        toggler::Style {
            background: if on { look.accent.into() } else { alpha(TEXT, 0.14).into() },
            background_border_width: 0.0,
            background_border_color: Color::TRANSPARENT,
            foreground: Color::WHITE.into(),
            foreground_border_width: 0.0,
            foreground_border_color: Color::TRANSPARENT,
            text_color: None,
            border_radius: None,
            padding_ratio: 0.1,
        }
    }
}

pub fn picker(look: Look) -> impl Fn(&iced::Theme, pick_list::Status) -> pick_list::Style {
    move |_t, status| pick_list::Style {
        text_color: TEXT,
        placeholder_color: FAINT,
        handle_color: SOFT,
        background: Color::WHITE.into(),
        border: Border {
            color: if matches!(status, pick_list::Status::Opened { .. }) { alpha(look.accent, 0.5) } else { HAIRLINE },
            width: 1.0,
            radius: 10.0.into(),
        },
    }
}

pub fn picker_menu(look: Look) -> impl Fn(&iced::Theme) -> iced::overlay::menu::Style {
    move |_t| iced::overlay::menu::Style {
        background: Color::WHITE.into(),
        border: Border { color: HAIRLINE, width: 1.0, radius: 10.0.into() },
        text_color: TEXT,
        selected_text_color: look.accent,
        selected_background: look.accent_soft.into(),
        shadow: Shadow { color: Color { a: 0.1, ..Color::BLACK }, offset: Vector::new(0.0, 6.0), blur_radius: 20.0 },
    }
}

pub fn toast() -> container::Style {
    container::Style {
        background: Some(Color { a: 0.92, ..rgb(0x27, 0x27, 0x2a) }.into()),
        text_color: Some(Color::WHITE),
        border: border::rounded(999),
        shadow: Shadow { color: Color { a: 0.18, ..Color::BLACK }, offset: Vector::new(0.0, 6.0), blur_radius: 20.0 },
        ..Default::default()
    }
}
