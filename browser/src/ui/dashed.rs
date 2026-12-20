//! A dashed hairline around what belongs to a private container. Drawn as
//! an SVG made at the element's exact size, so the dashes keep their length.

use super::Message;
use iced::widget::{responsive, svg};
use iced::{Color, Element, Fill};

fn hex(c: Color) -> String {
    let [r, g, b, _] = c.into_rgba8();
    format!("#{r:02x}{g:02x}{b:02x}")
}

pub fn dashed<'a>(color: Color, radius: f32) -> Element<'a, Message> {
    responsive(move |size| {
        let (w, h) = (size.width.max(2.0), size.height.max(2.0));
        let doc = format!(
            r#"<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}"><rect x="0.5" y="0.5" width="{rw}" height="{rh}" rx="{radius}" fill="none" stroke="{stroke}" stroke-opacity="{a}" stroke-width="1" stroke-dasharray="4 3"/></svg>"#,
            rw = w - 1.0,
            rh = h - 1.0,
            stroke = hex(color),
            a = color.a,
        );
        svg(svg::Handle::from_memory(doc.into_bytes())).width(Fill).height(Fill).into()
    })
    .into()
}
