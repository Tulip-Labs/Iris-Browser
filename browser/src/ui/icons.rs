//! The interface's icons: stroked, 24 px, tinted to the text colour.

use iced::widget::svg::Handle;
use std::sync::OnceLock;

macro_rules! icons {
    ($($name:ident => $file:literal),* $(,)?) => {
        $(
            pub fn $name() -> Handle {
                static H: OnceLock<Handle> = OnceLock::new();
                H.get_or_init(|| Handle::from_memory(include_bytes!(concat!("../../assets/icons/", $file)).as_slice())).clone()
            }
        )*
    };
}

icons! {
    back => "back.svg",
    forward => "forward.svg",
    reload => "reload.svg",
    stop => "stop.svg",
    plus => "plus.svg",
    close => "close.svg",
    shield_on => "shield_on.svg",
    shield_off => "shield_off.svg",
    settings => "settings.svg",
    split => "split.svg",
    lock => "lock.svg",
    globe => "globe.svg",
    search => "search.svg",
    history => "history.svg",
    tab => "tab.svg",
    mask => "mask.svg",
    layers => "layers.svg",
    pin => "pin.svg",
    trash => "trash.svg",
    tag => "tag.svg",
    tag_filled => "tag_filled.svg",
    sidebar => "sidebar.svg",
}

pub fn app() -> Handle {
    static H: OnceLock<Handle> = OnceLock::new();
    H.get_or_init(|| Handle::from_memory(include_bytes!("../../assets/iris.svg").as_slice())).clone()
}
