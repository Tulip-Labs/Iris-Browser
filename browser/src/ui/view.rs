//! What the interface looks like.

use super::dashed::dashed;
use super::page::PageView;
use super::style::{self, BOLD, FAINT, SOFT, TEXT, alpha, space_color};
use super::{ACCENT_FIELD, BAR, DIALOG, FIND, Iris, MenuAction, Message, Overlay, SAVE, Suggestion, Tab, icons};
use crate::engine::{DialogKind, Edit};
use crate::query::{self, Space, Target};
use crate::settings::{ACCENTS, SearchEngine, TabLayout};
use crate::store::SavedPage;
use iced::widget::scrollable::{Direction, Scrollbar};
use iced::widget::{
    Column, Id, Row, button, column, container, image, mouse_area, pick_list, progress_bar, row, scrollable, sensor, shader, space as gap,
    stack, svg, text, text_input, toggler,
};
use iced::{Alignment, Color, Element, Fill, Length, Padding};

pub const STRIP_H: f32 = 44.0;
pub const TOOLBAR_H: f32 = 52.0;
pub const SIDEBAR_W: f32 = 252.0;
const SIDE_GROUP: f32 = 172.0;
const PAD: f32 = 10.0;

type El<'a> = Element<'a, Message>;

fn ellipsize(s: &str, max: usize) -> String {
    if s.chars().count() <= max {
        s.to_owned()
    } else {
        let mut t: String = s.chars().take(max.saturating_sub(1)).collect();
        t.push('…');
        t
    }
}

fn icon(h: svg::Handle, size: f32, color: Color) -> El<'static> {
    svg(h).width(size).height(size).style(move |_t, _s| svg::Style { color: Some(color) }).into()
}

fn icon_button<'a>(h: svg::Handle, msg: Option<Message>, color: Color) -> El<'a> {
    let color = if msg.is_some() { color } else { alpha(FAINT, 0.7) };
    button(icon(h, 18.0, color)).padding(8).style(style::ghost).on_press_maybe(msg).into()
}

fn label<'a>(s: impl text::IntoFragment<'a>) -> text::Text<'a> {
    text(s).size(13).wrapping(text::Wrapping::None)
}

fn section<'a>(title: &'a str, body: impl Into<El<'a>>) -> El<'a> {
    column![text(title).size(12).font(BOLD).color(FAINT), body.into()].spacing(12).into()
}

impl Iris {
    // ---------------------------------------------------------------- pieces

    /// `@container`: a squircle with a 2px accent bar and a dot (a lock
    /// glyph for private ones)
    pub fn chip<'a>(&self, space: &Space) -> El<'a> {
        let color = space_color(space, &self.containers);
        let c = color.unwrap_or(SOFT);
        let glyph: El<'a> = if space.is_private() { icon(icons::lock(), 11.0, c) } else { text("●").size(8).color(c).into() };
        container(
            row![container(gap()).width(2).height(12).style(move |_t| style::bar(c)), glyph, text(space.to_string()).size(12)]
                .spacing(5)
                .align_y(Alignment::Center),
        )
        .padding([2, 7])
        .style(move |_t| style::space_chip(color))
        .into()
    }

    fn tag_pill<'a>(&self, tag: &str, count: Option<u32>, on: bool) -> El<'a> {
        let t = match count {
            Some(n) => format!("#{tag}  {n}"),
            None => format!("#{tag}"),
        };
        button(text(t).size(13)).padding([5, 12]).style(style::tag_pill(self.look, on)).on_press(Message::TagToggle(tag.to_owned())).into()
    }

    fn small_tag<'a>(&self, tag: &str) -> El<'a> {
        container(text(format!("#{tag}")).size(11).color(SOFT))
            .padding([2, 8])
            .style(|_t| container::Style {
                background: Some(style::NEUTRAL_TAG.into()),
                border: iced::border::rounded(999),
                ..Default::default()
            })
            .into()
    }

    fn lead<'a>(&self, t: &Tab) -> El<'a> {
        match (&t.favicon, t.loading) {
            (Some(h), _) => image(h.clone()).width(16).height(16).into(),
            (None, true) => text("●").size(9).color(self.look.accent).into(),
            (None, false) if t.space.is_private() => icon(icons::mask(), 16.0, style::PRIVATE),
            (None, false) if t.opened => icon(icons::globe(), 16.0, FAINT),
            _ => icon(icons::tab(), 16.0, FAINT),
        }
    }

    // ---------------------------------------------------------------- tabs

    fn tab_chip<'a>(&self, t: &Tab) -> El<'a> {
        let active = self.visible(t.id);
        let color = space_color(&t.space, &self.containers);
        let close = button(icon(icons::close(), 12.0, SOFT)).padding(4).style(style::ghost).on_press(Message::Close(t.id));
        let body = row![self.lead(t), label(ellipsize(&t.label(), 22)).color(if active { TEXT } else { SOFT }), gap().width(Fill), close]
            .spacing(8)
            .align_y(Alignment::Center)
            .padding(Padding { top: 0.0, right: 6.0, bottom: 0.0, left: 10.0 })
            .width(196)
            .height(32);
        let mut layers: Vec<El<'a>> = vec![body.into()];
        match (&t.space, color) {
            (Space::Named(_), Some(c)) => layers.push(
                container(container(gap()).width(Fill).height(2).style(move |_t| style::bar(c)))
                    .padding([0, 12])
                    .width(Fill)
                    .height(Fill)
                    .align_y(iced::alignment::Vertical::Top)
                    .into(),
            ),
            (Space::Private(_), _) => layers.push(dashed(alpha(style::PRIVATE, 0.7), 10.0)),
            _ => {}
        }
        button(stack(layers)).padding(0).style(style::tab(active)).on_press(Message::Select(t.id)).into()
    }

    fn strip<'a>(&self) -> El<'a> {
        let tabs = Row::with_children(self.tabs.iter().map(|t| self.tab_chip(t))).spacing(4);
        let tabs = scrollable(tabs).direction(Direction::Horizontal(Scrollbar::new().width(0).scroller_width(0))).width(Length::Shrink);
        let plus = button(icon(icons::plus(), 16.0, SOFT)).padding(8).style(style::ghost).on_press(Message::NewTab(None));
        container(row![tabs, plus].spacing(4).align_y(Alignment::Center))
            .padding(Padding { top: 8.0, right: PAD, bottom: 0.0, left: PAD })
            .height(STRIP_H)
            .width(Fill)
            .into()
    }

    fn side_row<'a>(&self, t: &Tab) -> El<'a> {
        let active = self.visible(t.id);
        let c = space_color(&t.space, &self.containers).unwrap_or(Color::TRANSPARENT);
        let close = button(icon(icons::close(), 12.0, SOFT)).padding(4).style(style::ghost).on_press(Message::Close(t.id));
        let body = row![
            container(gap()).width(2).height(16).style(move |_t| style::bar(c)),
            self.lead(t),
            label(ellipsize(&t.label(), 24)).color(if active { TEXT } else { SOFT }),
            gap().width(Fill),
            close
        ]
        .spacing(8)
        .align_y(Alignment::Center)
        .padding(Padding { top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 })
        .height(34);
        let mut layers: Vec<El<'a>> = vec![body.into()];
        if t.space.is_private() {
            layers.push(dashed(alpha(style::PRIVATE, 0.7), 10.0));
        }
        button(stack(layers)).padding(0).width(Fill).style(style::tab(active)).on_press(Message::Select(t.id)).into()
    }

    fn sidebar<'a>(&self) -> El<'a> {
        // tabs grouped by container, in the order the containers first appear
        let mut groups: Vec<(Space, Vec<&Tab>)> = Vec::new();
        for t in &self.tabs {
            match groups.iter_mut().find(|(s, _)| *s == t.space) {
                Some((_, v)) => v.push(t),
                None => groups.push((t.space.clone(), vec![t])),
            }
        }
        let mut list = Column::new().spacing(4);
        for (space, tabs) in groups {
            if space != Space::Default || self.tabs.iter().any(|t| t.space != Space::Default) {
                list = list.push(container(self.chip(&space)).padding(Padding { top: 8.0, right: 0.0, bottom: 2.0, left: 4.0 }));
            }
            for t in tabs {
                list = list.push(self.side_row(t));
            }
        }
        let head = row![
            svg(icons::app()).width(22).height(22),
            text("Iris").size(15).font(BOLD),
            gap().width(Fill),
            button(icon(icons::plus(), 16.0, SOFT)).padding(7).style(style::ghost).on_press(Message::NewTab(None))
        ]
        .spacing(10)
        .align_y(Alignment::Center);
        let foot = row![
            icon_button(icons::settings(), Some(Message::SettingsOpen), SOFT),
            gap().width(Fill),
            icon_button(icons::sidebar(), Some(Message::Layout(TabLayout::Horizontal)), SOFT),
        ];
        container(column![head, scrollable(list).height(Fill), foot].spacing(10)).padding(PAD).width(SIDEBAR_W).height(Fill).into()
    }

    // ---------------------------------------------------------------- toolbar

    fn smart_bar<'a>(&self) -> El<'a> {
        let width = self.bar.open.interpolate(520.0, 720.0, self.now);
        let bar: El<'a> = if self.bar.editing {
            text_input("Search, an address, #tags or @container", &self.bar.text)
                .id(Id::new(BAR))
                .on_input(Message::BarInput)
                .on_submit(Message::BarSubmit)
                .padding([10, 18])
                .size(14)
                .style(style::bar_input(self.look))
                .into()
        } else {
            let tab = self.active_tab();
            let (glyph, host): (El<'a>, El<'a>) = match tab {
                Some(t) if t.opened && !t.url.is_empty() => {
                    let secure = t.url.starts_with("https://");
                    let h = query::host(&t.url).unwrap_or_else(|| ellipsize(&t.url, 60));
                    (icon(if secure { icons::lock() } else { icons::globe() }, 13.0, SOFT), label(h).size(14).into())
                }
                _ => (icon(icons::search(), 14.0, FAINT), label("Search or type an address").size(14).color(FAINT).into()),
            };
            let centre = row![gap().width(Fill), glyph, host, gap().width(Fill)].spacing(8).height(Fill).align_y(Alignment::Center);
            let mut layers: Vec<El<'a>> = vec![centre.into()];
            if let Some(t) = tab.filter(|t| t.space != Space::Default) {
                layers.push(row![self.chip(&t.space), gap().width(Fill)].align_y(Alignment::Center).height(Fill).into());
            }
            if let Some(p) = tab.filter(|t| t.opened).and_then(|t| self.saved(&t.url)) {
                let tags = row(p.tags.iter().take(2).map(|t| self.small_tag(t))).spacing(4);
                layers.push(row![gap().width(Fill), tags].align_y(Alignment::Center).height(Fill).into());
            }
            button(stack(layers))
                .padding([0, 8])
                .height(38)
                .width(Fill)
                .style(style::pill_bar(self.look))
                .on_press(Message::BarFocus)
                .into()
        };
        container(bar).max_width(width).width(Fill).into()
    }

    fn toolbar<'a>(&self) -> El<'a> {
        let t = self.active_tab();
        let opened = t.is_some_and(|t| t.opened);
        let back = icon_button(icons::back(), t.filter(|t| t.back).map(|_| Message::Back), TEXT);
        let fwd = icon_button(icons::forward(), t.filter(|t| t.forward).map(|_| Message::Forward), TEXT);
        let reload = if t.is_some_and(|t| t.loading) {
            icon_button(icons::stop(), Some(Message::Stop), TEXT)
        } else {
            icon_button(icons::reload(), opened.then_some(Message::Reload), TEXT)
        };
        let left = row![back, fwd, reload].spacing(2).align_y(Alignment::Center).width(SIDE_GROUP);

        let host = t.filter(|t| t.opened).and_then(|t| query::host(&t.url));
        let shields: El<'a> = match (host, t) {
            (Some(h), Some(t)) => {
                let on = self.shields.site_on(&h);
                let n = t.shared.blocked();
                let color = if on { self.look.accent } else { FAINT };
                let mut r = row![icon(if on { icons::shield_on() } else { icons::shield_off() }, 18.0, color)]
                    .spacing(4)
                    .align_y(Alignment::Center);
                if on && n > 0 {
                    r = r.push(text(n.to_string()).size(12).color(color));
                }
                button(r).padding(8).style(style::ghost).on_press(Message::ShieldsSite).into()
            }
            _ => icon_button(icons::shield_on(), None, SOFT),
        };
        let saved = t.filter(|t| t.opened).is_some_and(|t| self.saved(&t.url).is_some());
        let save: El<'a> = if saved {
            button(icon(icons::tag_filled(), 18.0, self.look.accent)).padding(8).style(style::ghost).on_press(Message::SaveOpen).into()
        } else {
            icon_button(icons::tag(), opened.then_some(Message::SaveOpen), SOFT)
        };
        let split: El<'a> = if self.split.is_some() {
            button(icon(icons::split(), 18.0, self.look.accent))
                .padding(8)
                .style(style::ghost_active(self.look))
                .on_press(Message::Split)
                .into()
        } else {
            icon_button(icons::split(), Some(Message::Split), SOFT)
        };
        let mut right = row![gap().width(Fill), shields, save, split].spacing(2).align_y(Alignment::Center).width(SIDE_GROUP);
        if self.settings.tabs == TabLayout::Horizontal {
            right = right.push(icon_button(icons::settings(), Some(Message::SettingsOpen), SOFT));
        }
        let top = if self.settings.tabs == TabLayout::Vertical { 6.0 } else { 0.0 };
        container(row![left, container(self.smart_bar()).center_x(Fill), right].spacing(8).align_y(Alignment::Center))
            .padding(Padding { top, right: PAD, bottom: 0.0, left: PAD })
            .height(TOOLBAR_H + top)
            .width(Fill)
            .into()
    }

    fn progress<'a>(&self) -> El<'a> {
        match self.active_tab() {
            Some(t) if t.loading => {
                let accent = self.look.accent;
                container(progress_bar(0.0..=1.0, t.progress.max(0.08)).girth(2).style(move |_t| progress_bar::Style {
                    background: Color::TRANSPARENT.into(),
                    bar: accent.into(),
                    border: iced::border::rounded(1),
                }))
                .padding([0.0, PAD + 4.0])
                .height(2)
                .into()
            }
            _ => gap().height(2).into(),
        }
    }

    // ---------------------------------------------------------------- panes

    fn pane<'a>(&self, t: &Tab, focused: bool) -> El<'a> {
        if !t.opened {
            return self.tableau(t);
        }
        let id = t.id;
        let view = shader(PageView { tab: id, shared: t.shared.clone(), radius: style::RADIUS }).width(Fill).height(Fill);
        let sensed = sensor(view).on_show(move |s| Message::ViewSize(id, s)).on_resize(move |s| Message::ViewSize(id, s));
        let ring_color = if self.split.is_some() && focused { alpha(self.look.accent, 0.45) } else { style::HAIRLINE };
        let mut layers: Vec<El<'a>> = vec![
            container(sensed).style(|_t| style::page_frame()).width(Fill).height(Fill).into(),
            container(gap())
                .width(Fill)
                .height(Fill)
                .style(move |_t| container::Style {
                    border: iced::Border { color: ring_color, width: 1.0, radius: style::RADIUS.into() },
                    ..Default::default()
                })
                .into(),
        ];
        let problem = if t.crashed {
            Some(("This page stopped working.".to_owned(), "Reload"))
        } else {
            t.error.clone().map(|e| (format!("This page did not load: {e}"), "Try again"))
        };
        if let Some((msg, action)) = problem {
            let card = container(
                row![
                    text(msg).size(13),
                    button(text(action).size(13)).padding([6, 12]).style(style::primary(self.look)).on_press(Message::Reload)
                ]
                .spacing(16)
                .align_y(Alignment::Center),
            )
            .padding([10, 16])
            .style(|_t| style::popover());
            layers.push(container(card).center_x(Fill).padding(24).into());
        }
        if let (Some(find), true) = (&self.find, focused) {
            let bar = container(
                row![
                    text_input("Find on page", find)
                        .id(Id::new(FIND))
                        .on_input(Message::FindInput)
                        .on_submit(Message::FindNext(true))
                        .padding([7, 10])
                        .size(13)
                        .style(style::field(self.look)),
                    icon_button(icons::back(), Some(Message::FindNext(false)), SOFT),
                    icon_button(icons::forward(), Some(Message::FindNext(true)), SOFT),
                    icon_button(icons::close(), Some(Message::FindClose), SOFT),
                ]
                .spacing(2)
                .align_y(Alignment::Center),
            )
            .padding(6)
            .width(360)
            .style(|_t| style::popover());
            layers.push(container(bar).align_right(Fill).padding(12).into());
        }
        let pane = stack(layers);
        if self.split.is_some() && !focused { mouse_area(pane).on_press(Message::FocusPane(id)).into() } else { pane.into() }
    }

    fn content<'a>(&self) -> El<'a> {
        let Some(active) = self.active_tab() else { return gap().into() };
        let body: El<'a> = match self.split.and_then(|id| self.tab(id)) {
            Some(other) => {
                let (a, b) = if self.index(active.id) <= self.index(other.id) { (active, other) } else { (other, active) };
                row![self.pane(a, a.id == self.active), self.pane(b, b.id == self.active)].spacing(8).into()
            }
            None => self.pane(active, true),
        };
        let pad = if self.fullscreen { Padding::ZERO } else { Padding { top: 4.0, right: PAD, bottom: PAD, left: PAD } };
        container(body).padding(pad).width(Fill).height(Fill).into()
    }

    // ---------------------------------------------------------------- Tableau

    fn space_card<'a>(&self, space: &Space, current: &Space) -> El<'a> {
        let color = space_color(space, &self.containers).unwrap_or(FAINT);
        let open = self.tabs.iter().filter(|t| &t.space == space && t.opened).count();
        let saved = match space {
            Space::Named(slug) => {
                self.store.container_counts().unwrap_or_default().into_iter().find(|(c, _)| c.as_deref() == Some(slug)).map_or(0, |c| c.1)
            }
            Space::Default => self.store.container_counts().unwrap_or_default().into_iter().find(|(c, _)| c.is_none()).map_or(0, |c| c.1),
            Space::Private(_) => 0,
        };
        let detail = if space.is_private() { "Memory only".to_owned() } else { format!("{open} open · {saved} saved") };
        let on = space == current;
        let accent = self.look.accent;
        let card = button(
            row![
                container(gap()).width(3).height(34).style(move |_t| style::bar(color)),
                column![text(space.to_string()).size(15).font(BOLD), text(detail).size(12).color(SOFT).wrapping(text::Wrapping::None)]
                    .spacing(3)
            ]
            .spacing(12)
            .align_y(Alignment::Center)
            .padding([12, 14]),
        )
        .width(212)
        .style(move |t, s| {
            let mut st = style::card(t, s);
            if on {
                st.border.color = alpha(accent, 0.5);
            }
            st
        })
        .on_press(Message::UseSpace(space.clone()));
        if space.is_private() { stack![card, dashed(alpha(style::PRIVATE, 0.6), 12.0)].into() } else { card.into() }
    }

    fn page_card<'a>(&self, p: &SavedPage) -> El<'a> {
        let fav: El<'a> = match &p.favicon_path {
            Some(path) => image(image::Handle::from_path(path)).width(16).height(16).into(),
            None => icon(icons::globe(), 16.0, FAINT),
        };
        let host = query::host(&p.url).unwrap_or_else(|| p.url.clone());
        let mut top = row![fav, text(host).size(12).color(SOFT).wrapping(text::Wrapping::None), gap().width(Fill)]
            .spacing(8)
            .align_y(Alignment::Center);
        if p.container.is_some() {
            top = top.push(self.chip(&p.space()));
        }
        let tags = row(p.tags.iter().map(|t| self.small_tag(t))).spacing(4).wrap();
        button(column![top, text(ellipsize(&p.title, 70)).size(14).font(BOLD), tags].spacing(10).padding(14))
            .width(284)
            .style(style::card)
            .on_press(Message::OpenSaved(p.clone()))
            .into()
    }

    fn tableau<'a>(&self, t: &Tab) -> El<'a> {
        let mut spaces: Vec<Space> = vec![Space::Default];
        spaces.extend(self.containers.spaces());
        spaces.push(Space::Private(String::new()));
        let cards = row(spaces.iter().map(|s| self.space_card(s, &t.space))).spacing(12).wrap();

        let mut head = row![text("Tableau").size(30).font(BOLD), gap().width(Fill)].align_y(Alignment::Center);
        if t.space != Space::Default {
            head = head.push(row![text("New tab in").size(13).color(SOFT), self.chip(&t.space)].spacing(8).align_y(Alignment::Center));
        }

        let tags = self.store.top_tags(40).unwrap_or_default();
        let tag_body: El<'a> = if tags.is_empty() {
            text("Save a page with Ctrl+D and a few #tags; they gather here.").size(13).color(SOFT).into()
        } else {
            row(tags.iter().map(|(tag, n)| self.tag_pill(tag, Some(*n), self.filter.contains(tag)))).spacing(8).wrap().into()
        };

        let mut col = Column::new().spacing(30).push(
            column![head, text("Your spaces and your tags. In the bar, @ picks a container and # a tag.").size(13).color(SOFT)].spacing(6),
        );
        col = col.push(section("SPACES", cards));

        if !self.settings.pinned.is_empty() {
            let pins = row(self.settings.pinned.iter().map(|tag| {
                let n = tags.iter().find(|(t, _)| t == tag).map_or(0, |x| x.1);
                button(
                    row![
                        icon(icons::pin(), 14.0, self.look.accent),
                        text(format!("#{tag}")).size(15).font(BOLD),
                        gap().width(Fill),
                        text(n.to_string()).size(12).color(SOFT)
                    ]
                    .spacing(8)
                    .align_y(Alignment::Center)
                    .padding([12, 14]),
                )
                .width(212)
                .style(style::card)
                .on_press(Message::TagToggle(tag.clone()))
                .into()
            }))
            .spacing(12)
            .wrap();
            col = col.push(section("PINNED", pins));
        }
        col = col.push(section("TAGS", tag_body));

        let (title, pages) = if self.filter.is_empty() {
            ("RECENTLY SAVED", self.store.find_pages(&[], None, "", 12).unwrap_or_default())
        } else {
            ("SAVED", self.store.find_pages(&self.filter, None, "", 60).unwrap_or_default())
        };
        if !pages.is_empty() || !self.filter.is_empty() {
            let mut bar = row![text(title).size(12).font(BOLD).color(FAINT)].spacing(8).align_y(Alignment::Center);
            for tag in &self.filter {
                bar = bar.push(self.tag_pill(tag, None, true));
            }
            if !self.filter.is_empty() {
                bar = bar.push(gap().width(Fill));
                if let [one] = self.filter.as_slice() {
                    let pinned = self.settings.pinned.contains(one);
                    bar = bar.push(
                        button(text(if pinned { "Unpin" } else { "Pin" }).size(12))
                            .padding([5, 10])
                            .style(style::ghost)
                            .on_press(Message::TagPin(one.clone())),
                    );
                }
                bar = bar.push(button(text("Clear").size(12)).padding([5, 10]).style(style::ghost).on_press(Message::ClearFilter));
            }
            let grid: El<'a> = if pages.is_empty() {
                text("Nothing saved with these tags yet.").size(13).color(SOFT).into()
            } else {
                row(pages.iter().map(|p| self.page_card(p))).spacing(12).wrap().into()
            };
            col = col.push(column![bar, grid].spacing(12));
        }
        scrollable(container(col.padding([36, 40]).max_width(980)).center_x(Fill)).height(Fill).into()
    }

    // ---------------------------------------------------------------- overlays

    fn suggestion<'a>(&self, i: usize, s: &Suggestion) -> El<'a> {
        let selected = self.bar.selected == Some(i);
        let line = |glyph: El<'a>, title: String, sub: Option<String>| -> El<'a> {
            let mut c = column![label(ellipsize(&title, 80)).size(14)].spacing(2);
            if let Some(sub) = sub {
                c = c.push(label(ellipsize(&sub, 90)).size(12).color(SOFT));
            }
            row![glyph, c].spacing(12).align_y(Alignment::Center).into()
        };
        let body: El<'a> = match s {
            Suggestion::Go(Target::Url(u), space) => {
                let mut r = row![line(
                    icon(icons::globe(), 16.0, SOFT),
                    format!("Open {}", query::host(u).unwrap_or_else(|| u.clone())),
                    Some(u.clone())
                )]
                .spacing(8)
                .align_y(Alignment::Center);
                if let Some(sp) = space {
                    r = r.push(gap().width(Fill)).push(self.chip(sp));
                }
                r.into()
            }
            Suggestion::Go(Target::Search(w), space) => {
                let mut r = row![line(icon(icons::search(), 16.0, SOFT), format!("Search “{w}”"), Some(self.settings.search.to_string()))]
                    .spacing(8)
                    .align_y(Alignment::Center);
                if let Some(sp) = space {
                    r = r.push(gap().width(Fill)).push(self.chip(sp));
                }
                r.into()
            }
            Suggestion::Space { space, new } => {
                let what = if *new {
                    "New container, made when you open it".to_owned()
                } else {
                    match space {
                        Space::Default => "The everyday session".to_owned(),
                        Space::Named(slug) => self.containers.get(slug).map_or_else(|| slug.clone(), |c| c.name.clone()),
                        Space::Private(_) => "Private: memory only, gone with its last tab".to_owned(),
                    }
                };
                row![self.chip(space), text(what).size(13).color(SOFT)].spacing(12).align_y(Alignment::Center).into()
            }
            Suggestion::Tag(t) => row![icon(icons::tag(), 16.0, SOFT), self.tag_static(t)].spacing(12).align_y(Alignment::Center).into(),
            Suggestion::Reopen(space) => row![icon(icons::layers(), 16.0, SOFT), text("Open this page in").size(14), self.chip(space)]
                .spacing(10)
                .align_y(Alignment::Center)
                .into(),
            Suggestion::Tab { title, url, .. } => {
                line(icon(icons::tab(), 16.0, SOFT), title.clone(), Some(format!("Switch to tab · {url}")))
            }
            Suggestion::Saved(p) => {
                let tags = row(p.tags.iter().take(4).map(|t| self.small_tag(t))).spacing(4);
                row![line(icon(icons::tag_filled(), 16.0, self.look.accent), p.title.clone(), Some(p.url.clone())), gap().width(Fill), tags]
                    .spacing(8)
                    .align_y(Alignment::Center)
                    .into()
            }
            Suggestion::Visit(v) => line(
                icon(icons::history(), 16.0, SOFT),
                if v.title.is_empty() { v.url.clone() } else { v.title.clone() },
                Some(v.url.clone()),
            ),
        };
        button(body).padding([8, 12]).width(Fill).style(style::row(self.look, selected)).on_press(Message::BarPick(i)).into()
    }

    fn tag_static<'a>(&self, t: &str) -> El<'a> {
        container(text(format!("#{t}")).size(13).color(SOFT))
            .padding([3, 10])
            .style(|_t| container::Style {
                background: Some(style::NEUTRAL_TAG.into()),
                border: iced::border::rounded(999),
                ..Default::default()
            })
            .into()
    }

    fn chrome_top(&self) -> f32 {
        match self.settings.tabs {
            TabLayout::Horizontal => STRIP_H + TOOLBAR_H,
            TabLayout::Vertical => TOOLBAR_H + 6.0,
        }
    }

    fn chrome_left(&self) -> f32 {
        match self.settings.tabs {
            TabLayout::Horizontal => 0.0,
            TabLayout::Vertical => SIDEBAR_W,
        }
    }

    fn suggestions_layer<'a>(&self) -> El<'a> {
        let width = self.bar.open.interpolate(520.0, 720.0, self.now);
        let list = Column::with_children(self.bar.items.iter().enumerate().map(|(i, s)| self.suggestion(i, s))).spacing(2);
        let card = container(list).padding(6).width(Fill).style(|_t| style::popover());
        let side = SIDE_GROUP + PAD + 8.0;
        let under = row![
            gap().width(self.chrome_left() + side),
            container(container(card).max_width(width).width(Fill)).center_x(Fill),
            gap().width(side)
        ];
        column![
            gap().height(self.chrome_top() - 4.0),
            stack![mouse_area(container(gap()).width(Fill).height(Fill)).on_press(Message::BarBlur), under]
        ]
        .into()
    }

    fn modal<'a>(&self, card: impl Into<El<'a>>) -> El<'a> {
        stack![
            mouse_area(container(gap()).width(Fill).height(Fill).style(|_t| style::scrim())).on_press(Message::CloseOverlay),
            container(card).center(Fill)
        ]
        .into()
    }

    fn settings_card<'a>(&self) -> El<'a> {
        let swatches = row(ACCENTS.iter().map(|(name, hex)| {
            let c = style::hex(hex).unwrap_or(TEXT);
            let on = self.settings.accent.eq_ignore_ascii_case(hex);
            iced::widget::tooltip(
                button(gap().width(22).height(22)).padding(0).style(style::swatch(c, on)).on_press(Message::Accent((*hex).to_owned())),
                text(*name).size(12),
                iced::widget::tooltip::Position::Bottom,
            )
            .into()
        }))
        .spacing(10)
        .align_y(Alignment::Center);
        let hex = text_input("#7c3aed", &self.accent_input)
            .id(Id::new(ACCENT_FIELD))
            .on_input(Message::AccentInput)
            .padding([6, 10])
            .size(13)
            .width(110)
            .style(style::field(self.look));

        let layout = |l: TabLayout, name: &'static str| -> El<'a> {
            let on = self.settings.tabs == l;
            let b = button(text(name).size(13)).padding([6, 14]).on_press(Message::Layout(l));
            if on { b.style(style::ghost_active(self.look)).into() } else { b.style(style::ghost).into() }
        };

        let mut spaces = Column::new().spacing(6);
        for c in &self.containers.list {
            spaces = spaces.push(
                row![
                    self.chip(&Space::Named(c.slug.clone())),
                    text(c.name.clone()).size(13).color(SOFT),
                    gap().width(Fill),
                    button(icon(icons::trash(), 15.0, SOFT)).padding(6).style(style::ghost).on_press(Message::RemoveSpace(c.slug.clone()))
                ]
                .spacing(10)
                .align_y(Alignment::Center),
            );
        }

        let line = |name: &'static str, body: El<'a>| -> El<'a> {
            row![text(name).size(13).width(110).color(SOFT), body].spacing(12).align_y(Alignment::Center).into()
        };
        let card = column![
            row![text("Settings").size(20).font(BOLD), gap().width(Fill), icon_button(icons::close(), Some(Message::CloseOverlay), SOFT)]
                .align_y(Alignment::Center),
            line("Accent", row![swatches, gap().width(Fill), hex].spacing(10).align_y(Alignment::Center).into()),
            line(
                "Tabs",
                row![layout(TabLayout::Horizontal, "Across the top"), layout(TabLayout::Vertical, "In a sidebar")].spacing(6).into()
            ),
            line(
                "Search with",
                pick_list(&SearchEngine::ALL[..], Some(self.settings.search), Message::Search)
                    .text_size(13)
                    .padding([6, 10])
                    .style(style::picker(self.look))
                    .menu_style(style::picker_menu(self.look))
                    .into()
            ),
            line(
                "Shields",
                row![
                    toggler(self.settings.shields).on_toggle(Message::ShieldsAll).size(18).style(style::switch(self.look)),
                    text("Block ads and trackers everywhere").size(13)
                ]
                .spacing(10)
                .align_y(Alignment::Center)
                .into()
            ),
            column![text("Containers").size(13).color(SOFT), spaces, text("Type @name in the bar to make one.").size(12).color(FAINT)]
                .spacing(8),
            row![
                text("History").size(13).width(110).color(SOFT),
                button(text("Clear history").size(13)).padding([6, 12]).style(style::ghost).on_press(Message::ClearHistory)
            ]
            .spacing(12)
            .align_y(Alignment::Center),
        ]
        .spacing(18);
        container(card).padding(24).width(560).style(|_t| style::popover()).into()
    }

    fn save_card<'a>(&self, input: &str, existing: bool) -> El<'a> {
        let have = super::tags_of(input);
        let quick = self.store.top_tags(8).unwrap_or_default();
        let quick = row(quick.into_iter().filter(|(t, _)| !have.contains(t)).map(|(t, _)| {
            let next = format!("{}#{t} ", if input.is_empty() || input.ends_with(' ') { input.to_owned() } else { format!("{input} ") });
            button(text(format!("#{t}")).size(12))
                .padding([3, 10])
                .style(style::tag_pill(self.look, false))
                .on_press(Message::SaveInput(next))
                .into()
        }))
        .spacing(6)
        .wrap();
        let mut actions = row![gap().width(Fill)].spacing(8).align_y(Alignment::Center);
        if existing {
            actions =
                row![button(text("Remove").size(13)).padding([7, 12]).style(style::ghost).on_press(Message::SaveRemove), gap().width(Fill)]
                    .spacing(8)
                    .align_y(Alignment::Center);
        }
        actions =
            actions.push(button(text("Save").size(13)).padding([7, 16]).style(style::primary(self.look)).on_press(Message::SaveSubmit));
        let title = self.active_tab().map(|t| ellipsize(&t.label(), 46)).unwrap_or_default();
        let card = column![
            text(if existing { "Saved page" } else { "Save with tags" }).size(15).font(BOLD),
            text(title).size(12).color(SOFT),
            text_input("#read #rust …", input)
                .id(Id::new(SAVE))
                .on_input(Message::SaveInput)
                .on_submit(Message::SaveSubmit)
                .padding([8, 12])
                .size(14)
                .style(style::field(self.look)),
            quick,
            actions,
        ]
        .spacing(12);
        let card = container(card).padding(16).width(360).style(|_t| style::popover());
        stack![
            mouse_area(container(gap()).width(Fill).height(Fill)).on_press(Message::CloseOverlay),
            column![gap().height(self.chrome_top() - 2.0), container(card).align_right(Fill).padding([0.0, PAD + 40.0])]
        ]
        .into()
    }

    fn menu_card<'a>(&self, menu: &crate::engine::ContextMenu, at: iced::Point) -> El<'a> {
        let item = |name: String, action: MenuAction| -> El<'a> {
            button(text(name).size(13))
                .padding([7, 12])
                .width(Fill)
                .style(style::row(self.look, false))
                .on_press(Message::Menu(action))
                .into()
        };
        let rule = || -> El<'a> { container(gap()).height(1).width(Fill).style(|_t| style::bar(style::HAIRLINE)).into() };
        let spaces_row = |make: &dyn Fn(Space) -> MenuAction| -> El<'a> {
            let mut list: Vec<Space> = self.containers.spaces().collect();
            list.insert(0, Space::Default);
            list.push(Space::Private(String::new()));
            row(list
                .into_iter()
                .map(|s| button(self.chip(&s)).padding(2).style(style::ghost).on_press(Message::Menu(make(s.clone()))).into()))
            .spacing(4)
            .wrap()
            .into()
        };
        let caption = |s: &'static str| -> El<'a> { container(text(s).size(11).color(FAINT)).padding([4, 12]).into() };
        let tab = self.active_tab();
        let mut sections: Vec<Vec<El<'a>>> = Vec::new();
        if let Some(link) = &menu.link {
            let l = link.clone();
            sections.push(vec![
                item("Open link in new tab".into(), MenuAction::OpenLink { url: link.clone(), space: None, foreground: true }),
                item("Open link in background".into(), MenuAction::OpenLink { url: link.clone(), space: None, foreground: false }),
                caption("Open link in"),
                container(spaces_row(&move |s| MenuAction::OpenLink { url: l.clone(), space: Some(s), foreground: true }))
                    .padding([0, 8])
                    .into(),
                item("Copy link".into(), MenuAction::Copy(link.clone())),
            ]);
        }
        if let Some(src) = &menu.image {
            sections.push(vec![
                item("Open image in new tab".into(), MenuAction::OpenLink { url: src.clone(), space: None, foreground: true }),
                item("Copy image address".into(), MenuAction::Copy(src.clone())),
            ]);
        }
        if menu.editable {
            sections.push(vec![item("Undo".into(), MenuAction::Edit(Edit::Undo)), item("Redo".into(), MenuAction::Edit(Edit::Redo))]);
            sections.push(vec![
                item("Cut".into(), MenuAction::Edit(Edit::Cut)),
                item("Copy".into(), MenuAction::Edit(Edit::Copy)),
                item("Paste".into(), MenuAction::Edit(Edit::Paste)),
                item("Select all".into(), MenuAction::Edit(Edit::SelectAll)),
            ]);
        } else if let Some(sel) = &menu.selection {
            sections.push(vec![
                item("Copy".into(), MenuAction::Edit(Edit::Copy)),
                item(format!("Search “{}”", ellipsize(sel, 24)), MenuAction::Search(sel.clone())),
            ]);
        }
        if sections.is_empty() {
            let mut nav = Vec::new();
            if tab.is_some_and(|t| t.back) {
                nav.push(item("Back".into(), MenuAction::Back));
            }
            if tab.is_some_and(|t| t.forward) {
                nav.push(item("Forward".into(), MenuAction::Forward));
            }
            nav.push(item("Reload".into(), MenuAction::Reload));
            sections.push(nav);
            sections.push(vec![
                item("Save with tags…".into(), MenuAction::SavePage),
                caption("Open this page in"),
                container(spaces_row(&MenuAction::ReopenIn)).padding([0, 8]).into(),
            ]);
        }
        let mut col = Column::new().spacing(2);
        for (i, section) in sections.into_iter().enumerate() {
            if i > 0 {
                col = col.push(container(rule()).padding([4, 0]));
            }
            for e in section {
                col = col.push(e);
            }
        }
        let card = container(col).padding(6).width(260).style(|_t| style::popover());
        stack![
            mouse_area(container(gap()).width(Fill).height(Fill)).on_press(Message::CloseOverlay).on_right_press(Message::CloseOverlay),
            container(card).padding(Padding { top: at.y + 2.0, left: at.x + 2.0, right: 0.0, bottom: 0.0 })
        ]
        .into()
    }

    fn dialog_card<'a>(&self, d: &crate::engine::Dialog, input: &str) -> El<'a> {
        let origin = query::host(&d.origin).unwrap_or_else(|| d.origin.clone());
        let mut col = column![text(format!("{origin} says")).size(13).color(SOFT), text(d.message.clone()).size(15)].spacing(12);
        if d.kind == DialogKind::Prompt {
            col = col.push(
                text_input("", input)
                    .id(Id::new(DIALOG))
                    .on_input(Message::DialogInput)
                    .on_submit(Message::DialogReply(true))
                    .padding([8, 12])
                    .size(14)
                    .style(style::field(self.look)),
            );
        }
        let ok = button(text("OK").size(13)).padding([7, 18]).style(style::primary(self.look)).on_press(Message::DialogReply(true));
        let buttons: El<'a> = if d.kind == DialogKind::Alert {
            row![gap().width(Fill), ok].into()
        } else {
            row![
                gap().width(Fill),
                button(text("Cancel").size(13)).padding([7, 14]).style(style::ghost).on_press(Message::DialogReply(false)),
                ok
            ]
            .spacing(8)
            .into()
        };
        col = col.push(buttons);
        container(col).padding(22).width(420).style(|_t| style::popover()).into()
    }

    pub fn view(&self) -> El<'_> {
        let base: El<'_> = if self.fullscreen {
            self.content()
        } else {
            match self.settings.tabs {
                TabLayout::Horizontal => column![self.strip(), self.toolbar(), self.progress(), self.content()].into(),
                TabLayout::Vertical => row![self.sidebar(), column![self.toolbar(), self.progress(), self.content()]].into(),
            }
        };
        let look = self.look;
        let mut layers: Vec<El<'_>> = vec![container(base).width(Fill).height(Fill).style(move |_t| style::window(look)).into()];
        if self.bar.editing && !self.bar.items.is_empty() {
            layers.push(self.suggestions_layer());
        }
        match &self.overlay {
            Some(Overlay::Settings) => layers.push(self.modal(self.settings_card())),
            Some(Overlay::Save { input, existing }) => layers.push(self.save_card(input, *existing)),
            Some(Overlay::Menu { menu, at, .. }) => layers.push(self.menu_card(menu, *at)),
            Some(Overlay::Dialog { dialog, input, .. }) => layers.push(self.modal(self.dialog_card(dialog, input))),
            None => {}
        }
        if let Some(t) = &self.toast {
            layers.push(
                container(container(text(t.clone()).size(13)).padding([8, 16]).style(|_t| style::toast()))
                    .center_x(Fill)
                    .align_bottom(Fill)
                    .padding(22)
                    .into(),
            );
        }
        stack(layers).into()
    }
}
