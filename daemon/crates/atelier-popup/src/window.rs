//! layer-shell の窓を作り、標準入力の内容を映す。
//!
//! 窓は下端中央に置いたまま動かさず、その中でカードを動かす。窓は大きくする方向にだけ変える
//! （縮めると、新しい大きさが反映されるまでの1フレームで中身の位置がずれる）。
//!
//! 描き直すのは動いている間だけで、フレームクロック（tick callback）で進める。止まっている間は、
//! 約 30ms ごとに標準入力と表示時間を確かめるだけ。

use std::cell::RefCell;
use std::io::{BufRead, Write};
use std::process::ExitCode;
use std::rc::Rc;
use std::sync::mpsc::{self, Receiver, TryRecvError};
use std::time::{Duration, Instant};

use atelier_core::popup::{ACK, Action, EXIT_UNSUPPORTED, PopupMessage};
use gtk4::prelude::*;
use gtk4::{cairo, gdk, gio, glib};
use gtk4_layer_shell::{Edge, KeyboardMode, Layer, LayerShell};

use crate::content::{self, Diagram, Palette};
use crate::draw::{self, GLOW};
use crate::motion::{self, Pose};

/// 出てから消え終わるまでの時間。配列図を見る分、接続は少し長い。
const SHOW_CONNECTED: f64 = 3.0;
const SHOW_DISCONNECTED: f64 = 2.5;
const POLL: Duration = Duration::from_millis(30);
/// 静止したカードの下端の、画面の下端からの距離。
const BOTTOM_MARGIN: i32 = 67;
/// 窓の中でカードの周りに取る余白。下は登場と退場でカードが動く分。
const ROOM_TOP: f64 = 16.0;
const ROOM_BOTTOM: f64 = 48.0;
const ROOM_SIDE: f64 = 4.0;
/// 下から出るときの距離と、取り外しで沈む距離。
const RISE: f64 = 44.0;
const SINK: f64 = 24.0;
/// 波が始まるまでの、カードが出始めてからの時間。
const WAVE_DELAY: f64 = 0.12;
const ICON_SIZE: i32 = 24;

pub fn run() -> ExitCode {
    // 引数は読まないし、GTK にも渡さない
    if gtk4::init().is_err() || !gtk4_layer_shell::is_supported() {
        eprintln!("atelier-popup: この環境では表示できません（Wayland の layer-shell が必要です）");
        return ExitCode::from(EXIT_UNSUPPORTED);
    }
    let popup = Popup::new();
    let lines = read_stdin();
    let main_loop = glib::MainLoop::new(None, false);
    let quit = main_loop.clone();
    popup.drive(lines, move || quit.quit());
    main_loop.run();
    ExitCode::SUCCESS
}

/// 標準入力は専用のスレッドで読む（GTK のスレッドを待たせない）。閉じられたらチャネルも閉じる。
fn read_stdin() -> Receiver<Vec<u8>> {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().split(b'\n') {
            let Ok(line) = line else { break };
            if tx.send(line).is_err() {
                break;
            }
        }
    });
    rx
}

/// 画面の部品。GTK の部品は参照カウントされた取っ手なので、clone しても同じ部品を指す。
#[derive(Clone)]
struct Widgets {
    window: gtk4::Window,
    /// カードを置く場所。全体の不透明度もここで変える。
    stage: gtk4::Fixed,
    card: gtk4::DrawingArea,
    content: gtk4::Box,
    small: gtk4::Box,
    icon: gtk4::DrawingArea,
    text: gtk4::Label,
    big: gtk4::Box,
    diagram: gtk4::DrawingArea,
    name: gtk4::Label,
    status: gtk4::Label,
}

/// 表示の状態。時刻はどれも `Instant`、動きはそこからの経過時間で決める。
struct State {
    message: Option<PopupMessage>,
    diagram: Option<(Diagram, Vec<f64>)>,
    /// 動きを省く設定。
    animate: bool,
    /// 登場の始点。`start` は最初のフレームで決める（窓が出るまでの時間で動きが飛ばないように）。
    from: Pose,
    start: Option<Instant>,
    wave: bool,
    /// 消え始める時刻。
    leave_at: Instant,
    /// 消えながら沈む量。
    sink: f64,
    /// カードの大きさの移り変わり。
    size_from: (f64, f64),
    size_to: (f64, f64),
    /// 中身を差し替えたときの、中身の薄さの始点。
    content_from: f64,
    /// 窓の大きさ。
    stage_size: (f64, f64),
    ticking: bool,
}

impl State {
    fn elapsed(&self, now: Instant) -> f64 {
        self.start
            .map_or(0.0, |s| now.saturating_duration_since(s).as_secs_f64())
    }

    fn pose(&self, now: Instant) -> Pose {
        let entering = |at: Instant| {
            if self.animate {
                motion::entering(self.from, self.elapsed(at))
            } else {
                Pose {
                    offset: 0.0,
                    opacity: 1.0,
                }
            }
        };
        if now < self.leave_at || !self.animate {
            entering(now)
        } else {
            let since = now.duration_since(self.leave_at).as_secs_f64();
            motion::leaving(entering(self.leave_at), since, self.sink)
        }
    }

    fn card_size(&self, now: Instant) -> (f64, f64) {
        let p = if self.animate {
            motion::EFFECTS.at(self.elapsed(now))
        } else {
            1.0
        };
        let lerp = |a: f64, b: f64| a + (b - a) * p;
        (
            lerp(self.size_from.0, self.size_to.0),
            lerp(self.size_from.1, self.size_to.1),
        )
    }

    fn wave_time(&self, now: Instant) -> Option<f64> {
        (self.wave && self.start.is_some()).then(|| self.elapsed(now) - WAVE_DELAY)
    }

    /// まだ描き直しが要るか。
    fn moving(&self, now: Instant) -> bool {
        self.animate
            && (self.start.is_none()
                || self.elapsed(now) < motion::SETTLE
                || self.wave_time(now).is_some_and(|t| t <= motion::WAVE)
                || now >= self.leave_at)
    }
}

struct Popup {
    widgets: Widgets,
    state: Rc<RefCell<State>>,
}

impl Popup {
    fn new() -> Self {
        let palette: &'static Palette = if prefers_dark() {
            &content::DARK
        } else {
            &content::LIGHT
        };
        let animate = gtk4::Settings::default().is_none_or(|s| s.is_gtk_enable_animations());
        let state = Rc::new(RefCell::new(State {
            message: None,
            diagram: None,
            animate,
            from: Pose {
                offset: 0.0,
                opacity: 0.0,
            },
            start: None,
            wave: false,
            leave_at: Instant::now(),
            sink: 0.0,
            size_from: (0.0, 0.0),
            size_to: (0.0, 0.0),
            content_from: 1.0,
            stage_size: (0.0, 0.0),
            ticking: false,
        }));
        let widgets = build(palette, &state);
        Self { widgets, state }
    }

    fn show(&self, message: PopupMessage) {
        let w = &self.widgets;
        let now = Instant::now();
        let mut state = self.state.borrow_mut();
        let first = state.message.is_none();
        let PopupMessage::Connection { action, .. } = &message;
        let connected = *action == Action::Connected;

        // 今の見た目から次の動きを始める（消えかけなら戻る）
        let from = if first {
            Pose {
                offset: if connected { RISE } else { 0.0 },
                opacity: 0.0,
            }
        } else {
            state.pose(now)
        };
        let old_size = (!first).then(|| state.card_size(now));

        let diagram = Diagram::of(&message).map(|d| {
            let distances = d.distances();
            (d, distances)
        });
        w.small.set_visible(diagram.is_none());
        w.big.set_visible(diagram.is_some());
        // `set_text` はマークアップを解釈しない
        match &diagram {
            Some((d, _)) => {
                w.diagram.set_content_width((d.width + GLOW * 2.0).ceil() as i32);
                w.diagram
                    .set_content_height((d.height + GLOW * 2.0).ceil() as i32);
                w.name.set_text(&message.display_name());
                w.status.set_text(message.status());
                w.content.set_css_classes(&["atelier-content", "atelier-big"]);
            }
            None => {
                w.text.set_text(&message.text());
                w.content.set_css_classes(&["atelier-content", "atelier-small"]);
            }
        }
        let (_, width, _, _) = w.content.measure(gtk4::Orientation::Horizontal, -1);
        let (_, height, _, _) = w.content.measure(gtk4::Orientation::Vertical, width);
        let size = (f64::from(width), f64::from(height));

        let total = if connected {
            SHOW_CONNECTED
        } else {
            SHOW_DISCONNECTED
        };
        state.wave = connected && diagram.is_some();
        state.diagram = diagram;
        state.from = from;
        state.start = None;
        state.leave_at = now + Duration::from_secs_f64(total - motion::LEAVE);
        state.sink = if connected { 0.0 } else { SINK };
        state.size_from = old_size.unwrap_or(size);
        state.size_to = size;
        state.content_from = if first { 1.0 } else { 0.0 };
        state.message = Some(message);

        let stage = (
            state
                .stage_size
                .0
                .max(size.0.max(state.size_from.0) + ROOM_SIDE * 2.0),
            state
                .stage_size
                .1
                .max(size.1.max(state.size_from.1) + ROOM_TOP + ROOM_BOTTOM),
        );
        state.stage_size = stage;
        drop(state);
        w.stage
            .set_size_request(stage.0.ceil() as i32, stage.1.ceil() as i32);
        place(w, &self.state.borrow(), now);
        w.icon.queue_draw();
        w.diagram.queue_draw();
        w.window.present();
        start_ticking(w, &self.state);
    }

    /// 約 30ms ごとに、届いた行の反映と表示時間の確認をする。終わるときに `quit` を呼ぶ。
    fn drive(self, lines: Receiver<Vec<u8>>, quit: impl Fn() + 'static) {
        // 1行も来なくても、この時間で終わる
        let give_up = Instant::now() + Duration::from_secs_f64(SHOW_DISCONNECTED);
        glib::timeout_add_local(POLL, move || {
            // 終了を決める前に、必ず未処理の行を確かめる
            let closed = loop {
                match lines.try_recv() {
                    Ok(line) => match content::parse_line(&line) {
                        Ok(message) => {
                            self.show(message);
                            // 手で実行して閉じていても落ちないように、失敗は無視する
                            let mut out = std::io::stdout().lock();
                            let _ = writeln!(out, "{ACK}").and_then(|()| out.flush());
                        }
                        Err(e) => eprintln!("atelier-popup: 読めない行を無視します: {e}"),
                    },
                    Err(TryRecvError::Empty) => break false,
                    Err(TryRecvError::Disconnected) => break true,
                }
            };
            let now = Instant::now();
            // 時刻だけで決める（画面が消えていてフレームが来なくても終わる）
            let (done, leaving) = {
                let state = self.state.borrow();
                if state.message.is_none() {
                    // 何も出さないまま入力が閉じたら、待たずに終わる
                    (closed || now >= give_up, false)
                } else {
                    let end = state.leave_at + Duration::from_secs_f64(motion::LEAVE);
                    (now >= end, now >= state.leave_at)
                }
            };
            if done {
                quit();
                return glib::ControlFlow::Break;
            }
            if leaving {
                start_ticking(&self.widgets, &self.state);
            }
            glib::ControlFlow::Continue
        });
    }
}

fn build(palette: &'static Palette, state: &Rc<RefCell<State>>) -> Widgets {
    let window = gtk4::Window::new();
    window.add_css_class("atelier-popup");
    window.set_decorated(false);
    window.init_layer_shell();
    window.set_namespace(Some("atelier-popup"));
    window.set_layer(Layer::Overlay);
    // 下端だけに付けると、横は中央になる。モニターは指定せずコンポジタに任せる
    window.set_anchor(Edge::Bottom, true);
    window.set_margin(Edge::Bottom, BOTTOM_MARGIN - ROOM_BOTTOM as i32);
    window.set_keyboard_mode(KeyboardMode::None);

    let label = |class: Option<&str>| {
        let label = gtk4::Label::new(None);
        if let Some(class) = class {
            label.add_css_class(class);
        }
        label
    };
    let icon = gtk4::DrawingArea::new();
    icon.set_content_width(ICON_SIZE);
    icon.set_content_height(ICON_SIZE);
    icon.set_valign(gtk4::Align::Center);
    let shared = state.clone();
    icon.set_draw_func(move |_, cr, width, _| {
        if let Some(message) = &shared.borrow().message {
            draw::icon(cr, content::icon(message), f64::from(width), palette.text);
        }
    });
    let text = label(None);
    let small = gtk4::Box::new(gtk4::Orientation::Horizontal, 12);
    small.append(&icon);
    small.append(&text);

    let diagram = gtk4::DrawingArea::new();
    diagram.set_halign(gtk4::Align::Center);
    let shared = state.clone();
    diagram.set_draw_func(move |_, cr, _, _| {
        let state = shared.borrow();
        if let Some((d, distances)) = &state.diagram {
            let wave = state.wave_time(Instant::now()).filter(|_| state.animate);
            draw::diagram(cr, d, distances, wave, palette);
        }
    });
    let name = label(None);
    name.set_margin_top(5);
    let status = label(Some("atelier-status"));
    let big = gtk4::Box::new(gtk4::Orientation::Vertical, 1);
    big.append(&diagram);
    big.append(&name);
    big.append(&status);

    let content = gtk4::Box::new(gtk4::Orientation::Vertical, 0);
    content.append(&small);
    content.append(&big);

    let card = gtk4::DrawingArea::new();
    card.set_draw_func(move |_, cr, width, height| {
        draw::card(cr, f64::from(width), f64::from(height), palette);
    });

    let stage = gtk4::Fixed::new();
    stage.put(&card, 0.0, 0.0);
    stage.put(&content, 0.0, 0.0);
    stage.set_opacity(0.0);
    window.set_child(Some(&stage));

    let provider = gtk4::CssProvider::new();
    provider.load_from_string(&palette.css());
    if let Some(display) = gdk::Display::default() {
        gtk4::style_context_add_provider_for_display(
            &display,
            &provider,
            gtk4::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
    }

    // 入力領域を空にして、クリックを下の窓に通す
    window.connect_realize(|window| {
        if let Some(surface) = window.surface() {
            surface.set_input_region(Some(&cairo::Region::create()));
            surface.connect_layout(|surface, _, _| {
                surface.set_input_region(Some(&cairo::Region::create()));
            });
        }
    });

    Widgets {
        window,
        stage,
        card,
        content,
        small,
        icon,
        text,
        big,
        diagram,
        name,
        status,
    }
}

/// カードと中身を、今の時刻の位置・大きさ・濃さにする。
fn place(w: &Widgets, state: &State, now: Instant) {
    let pose = state.pose(now);
    let (width, height) = state.card_size(now);
    let (stage_width, stage_height) = state.stage_size;
    let bottom = stage_height.ceil() - ROOM_BOTTOM + pose.offset;
    w.card.set_content_width(width.round() as i32);
    w.card.set_content_height(height.round() as i32);
    w.stage.move_(
        &w.card,
        ((stage_width.ceil() - width) / 2.0).round(),
        bottom - height.round(),
    );
    // 中身はカードの中央に置く（大きさが移り変わる間も）。ただし中身の下端はカードより下げない
    // （下の余白を越えると窓が伸びて、カードの位置がずれる）
    let (content_width, content_height) = state.size_to;
    w.stage.move_(
        &w.content,
        ((stage_width.ceil() - content_width) / 2.0).round(),
        (bottom - (height + content_height) / 2.0).min(bottom - content_height),
    );
    let fade = if state.animate {
        motion::EFFECTS.at(state.elapsed(now))
    } else {
        1.0
    };
    w.content
        .set_opacity(state.content_from + (1.0 - state.content_from) * fade);
    w.stage.set_opacity(pose.opacity);
}

/// 動いている間だけ、フレームごとに位置を進めて描き直す。
fn start_ticking(w: &Widgets, state: &Rc<RefCell<State>>) {
    if std::mem::replace(&mut state.borrow_mut().ticking, true) {
        return;
    }
    let widgets = w.clone();
    let state = state.clone();
    w.window.add_tick_callback(move |_, _| {
        let now = Instant::now();
        let mut s = state.borrow_mut();
        s.start.get_or_insert(now);
        place(&widgets, &s, now);
        let moving = s.moving(now);
        // 波が終わった直後の1回まで描いて、元の色に戻す
        if s.wave_time(now).is_some_and(|t| t <= motion::WAVE + 0.1) {
            widgets.diagram.queue_draw();
        }
        if moving {
            glib::ControlFlow::Continue
        } else {
            s.ticking = false;
            glib::ControlFlow::Break
        }
    });
}

/// システムが暗い配色を選んでいるか。分からなければ暗い方にする。
fn prefers_dark() -> bool {
    // GTK 4.20 以降は、システムの設定がこのプロパティに入る（古い GTK には無い）
    let property = "gtk-interface-color-scheme";
    if let Some(settings) = gtk4::Settings::default()
        && settings.find_property(property).is_some()
    {
        let value = settings.property_value(property);
        match glib::EnumValue::from_value(&value).map(|(_, v)| v.nick()) {
            Some("light") => return false,
            Some("dark") => return true,
            _ => {}
        }
    }
    // GNOME 系の設定。schema が無い環境で `gio::Settings::new` を呼ぶと落ちるので、先に確かめる
    let schema = "org.gnome.desktop.interface";
    let has_key = gio::SettingsSchemaSource::default()
        .and_then(|source| source.lookup(schema, true))
        .is_some_and(|s| s.has_key("color-scheme"));
    !(has_key && gio::Settings::new(schema).string("color-scheme") == "prefer-light")
}
