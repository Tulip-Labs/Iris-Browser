//! A tab's page as an iced widget: draws the tab's texture and turns the
//! mouse over it into CEF input.

use super::Message;
use crate::engine::{Button, Cursor, MouseInput, TabId, TabShared};
use crate::gpu::PagePrimitive;
use crate::keys;
use iced::advanced::mouse;
use iced::keyboard::{self, Modifiers};
use iced::widget::shader::{self, Action};
use iced::{Event, Point, Rectangle};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub struct PageView {
    pub tab: TabId,
    pub shared: Arc<TabShared>,
    pub radius: f32,
}

#[derive(Default)]
pub struct PageState {
    inside: bool,
    buttons: u32,
    mods: Modifiers,
    last_click: Option<(Instant, Point, Button, i32)>,
}

const DOUBLE_CLICK: Duration = Duration::from_millis(450);
const LINE: f32 = 40.0;

fn button(b: mouse::Button) -> Option<(Button, u32)> {
    match b {
        mouse::Button::Left => Some((Button::Left, keys::LEFT_BUTTON)),
        mouse::Button::Middle => Some((Button::Middle, keys::MIDDLE_BUTTON)),
        mouse::Button::Right => Some((Button::Right, keys::RIGHT_BUTTON)),
        _ => None,
    }
}

impl PageView {
    fn input(&self, input: MouseInput, at: Point) -> Option<Action<Message>> {
        Some(Action::publish(Message::Page { tab: self.tab, input, at }).and_capture())
    }
}

impl shader::Program<Message> for PageView {
    type State = PageState;
    type Primitive = PagePrimitive;

    fn update(&self, st: &mut PageState, event: &Event, bounds: Rectangle, cursor: mouse::Cursor) -> Option<Action<Message>> {
        let local = |p: Point| ((p.x - bounds.x).round() as i32, (p.y - bounds.y).round() as i32);
        match event {
            Event::Keyboard(keyboard::Event::ModifiersChanged(m)) => {
                st.mods = *m;
                None
            }
            Event::Mouse(mouse::Event::CursorMoved { position }) => {
                let (x, y) = local(*position);
                let mods = keys::flags(st.mods) | st.buttons;
                if bounds.contains(*position) || st.buttons != 0 {
                    st.inside = bounds.contains(*position);
                    self.input(MouseInput::Move { x, y, mods }, *position)
                } else if std::mem::take(&mut st.inside) {
                    self.input(MouseInput::Leave { x, y, mods }, *position)
                } else {
                    None
                }
            }
            Event::Mouse(mouse::Event::CursorLeft) if std::mem::take(&mut st.inside) && st.buttons == 0 => {
                Some(Action::publish(Message::Page {
                    tab: self.tab,
                    input: MouseInput::Leave { x: -1, y: -1, mods: 0 },
                    at: Point::ORIGIN,
                }))
            }
            Event::Mouse(mouse::Event::ButtonPressed(b)) => {
                let at = cursor.position_over(bounds)?;
                match b {
                    mouse::Button::Back => return Some(Action::publish(Message::Back).and_capture()),
                    mouse::Button::Forward => return Some(Action::publish(Message::Forward).and_capture()),
                    _ => {}
                }
                let (button, flag) = button(*b)?;
                let now = Instant::now();
                let clicks = match st.last_click {
                    Some((t, p, last, n)) if last == button && now - t < DOUBLE_CLICK && p.distance(at) < 5.0 => (n % 3) + 1,
                    _ => 1,
                };
                st.last_click = Some((now, at, button, clicks));
                st.buttons |= flag;
                let (x, y) = local(at);
                let mods = keys::flags(st.mods) | st.buttons;
                self.input(MouseInput::Button { x, y, mods, button, up: false, clicks }, at)
            }
            Event::Mouse(mouse::Event::ButtonReleased(b)) => {
                let (button, flag) = button(*b)?;
                if st.buttons & flag == 0 {
                    return None;
                }
                st.buttons &= !flag;
                let at = cursor.position()?;
                let (x, y) = local(at);
                let clicks = st.last_click.map_or(1, |c| c.3);
                let mods = keys::flags(st.mods) | st.buttons;
                self.input(MouseInput::Button { x, y, mods, button, up: true, clicks }, at)
            }
            Event::Mouse(mouse::Event::WheelScrolled { delta }) => {
                let at = cursor.position_over(bounds)?;
                let (dx, dy) = match *delta {
                    mouse::ScrollDelta::Lines { x, y } => (x * LINE, y * LINE),
                    mouse::ScrollDelta::Pixels { x, y } => (x, y),
                };
                let (x, y) = local(at);
                let mods = keys::flags(st.mods) | st.buttons;
                // Ctrl and the wheel: zoom, as everywhere
                if st.mods.command() {
                    let step = if dy > 0.0 { 1 } else { -1 };
                    return Some(Action::publish(Message::Zoom(step)).and_capture());
                }
                self.input(MouseInput::Wheel { x, y, mods, dx: dx.round() as i32, dy: dy.round() as i32 }, at)
            }
            _ => None,
        }
    }

    fn draw(&self, _st: &PageState, _cursor: mouse::Cursor, _bounds: Rectangle) -> PagePrimitive {
        PagePrimitive { shared: self.shared.clone(), radius: self.radius }
    }

    fn mouse_interaction(&self, _st: &PageState, bounds: Rectangle, cursor: mouse::Cursor) -> mouse::Interaction {
        if !cursor.is_over(bounds) {
            return mouse::Interaction::default();
        }
        use mouse::Interaction as I;
        match self.shared.cursor() {
            Cursor::Pointer => I::Idle,
            Cursor::Hand => I::Pointer,
            Cursor::Text => I::Text,
            Cursor::Wait => I::Wait,
            Cursor::Progress => I::Progress,
            Cursor::Crosshair => I::Crosshair,
            Cursor::Grab => I::Grab,
            Cursor::Grabbing => I::Grabbing,
            Cursor::NotAllowed => I::NotAllowed,
            Cursor::ResizeH => I::ResizingHorizontally,
            Cursor::ResizeV => I::ResizingVertically,
            Cursor::Move => I::Move,
            Cursor::Help => I::Help,
            Cursor::None => I::Hidden,
        }
    }
}
